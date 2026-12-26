import DriftCore
import Testing
@testable import DriftMeasurement

@Suite("Программы и группировка")
struct ProgramResolverTests {
    private static let chrome = "/Applications/Google Chrome.app"
    private static let helper = chrome
        + "/Contents/Frameworks/Google Chrome Framework.framework/Versions/143.0/Helpers/Google Chrome Helper.app"
    private static let webKit = "/System/Library/Frameworks/WebKit.framework/Versions/A/XPCServices/"
        + "com.apple.WebKit.Networking.xpc/Contents/MacOS/com.apple.WebKit.Networking"
    private static let wireGuard = "/Applications/WireGuard.app"

    private func resolver(
        _ paths: [Int32: String], responsible: [Int32: Int32] = [:]
    ) -> ProgramResolver {
        ProgramResolver(environment: .init(
            path: { paths[$0] },
            responsiblePID: { responsible[$0] },
            info: { bundle in
                switch bundle {
                case Self.chrome: ["CFBundleIdentifier": "com.google.Chrome", "CFBundleExecutable": "Google Chrome"]
                case Self.helper: ["CFBundleIdentifier": "com.google.Chrome.helper"]
                case "/Applications/Safari.app":
                    ["CFBundleIdentifier": "com.apple.Safari", "CFBundleExecutable": "Safari"]
                case Self.wireGuard: ["CFBundleIdentifier": "com.wireguard.macos"]
                case Self.wireGuard + "/Contents/PlugIns/WireGuardNetworkExtension.appex": [
                    "CFBundleIdentifier": "com.wireguard.macos.network-extension",
                    "NSExtension": ["NSExtensionPointIdentifier": "com.apple.networkextension.packet-tunnel"],
                ]
                default: bundle.hasSuffix(".xpc") ? ["CFBundleIdentifier": "com.apple.WebKit.Networking"] : nil
                }
            }
        ))
    }

    private func process(_ pid: Int32, start: Int64? = 1) -> ProcessInstance {
        ProcessInstance(pid: pid, startTime: start)
    }

    @Test("Помощник попадает в группу основного приложения и не зависит от версии в пути")
    func helper() {
        let resolver = resolver([1: Self.chrome + "/Contents/MacOS/Google Chrome",
                                 2: Self.helper + "/Contents/MacOS/Google Chrome Helper"])
        let main = resolver.program(for: process(1), shortName: "Google Chrome")
        let helper = resolver.program(for: process(2), shortName: "Google Chrome H")
        #expect(main.id == ProgramID("com.google.Chrome"))
        #expect(main.id == main.group.id)
        #expect(helper.id == ProgramID("com.google.Chrome/com.google.Chrome.helper"))
        #expect(helper.name == "Google Chrome Helper")
        #expect(helper.group == main.group)
        #expect(helper.group.name == "Google Chrome")
        #expect(helper.kind == .app)
    }

    @Test("Система симулятора iOS не смешивается с процессами Mac")
    func simulator() {
        let root = "/Library/Developer/CoreSimulator/Volumes/iOS_1/Runtimes/iOS 27.3.simruntime/Contents/Resources/RuntimeRoot"
        let resolver = resolver([1: "/usr/libexec/apsd", 2: root + "/usr/libexec/apsd", 3: Self.webKit, 4: root + Self.webKit])
        let mac = resolver.program(for: process(1), shortName: "apsd")
        let simulated = resolver.program(for: process(2), shortName: "apsd")
        #expect(mac.id != simulated.id)
        #expect(simulated.name == "apsd")
        #expect(simulated.group.name == "Simulator")
        #expect(simulated.kind == .system)
        let web = resolver.program(for: process(3), shortName: "com.apple.WebKi")
        let simulatedWeb = resolver.program(for: process(4), shortName: "com.apple.WebKi")
        #expect(web.id != simulatedWeb.id)
        #expect(simulatedWeb.group == simulated.group)
    }

    @Test("Сетевой процесс WebKit относится к Safari")
    func webKit() {
        let safari = "/System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app/Contents/MacOS/Safari"
        let resolver = resolver([1: safari, 2: Self.webKit], responsible: [2: 1])
        let network = resolver.program(for: process(2), shortName: "com.apple.WebKi")
        #expect(network.group.id == ProgramID("com.apple.Safari"))
        #expect(network.group.name == "Safari")
        #expect(resolver.program(for: process(1), shortName: "Safari").group == network.group)
    }

    @Test("Системный демон, сторонняя утилита и полное имя вместо обрезанного")
    func plainExecutables() {
        let resolver = resolver([1: "/usr/libexec/apsd", 2: "/opt/homebrew/bin/averyveryverylongtool"])
        let daemon = resolver.program(for: process(1), shortName: "apsd")
        #expect(daemon.kind == .system)
        #expect(daemon.id == ProgramID("/usr/libexec/apsd"))
        let tool = resolver.program(for: process(2), shortName: "averyveryverylo")
        #expect(tool.kind == .tool)
        #expect(tool.name == "averyveryverylongtool")
    }

    @Test("Повтор PID даёт другую программу")
    func reusedPID() {
        var paths: [Int32: String] = [1: "/usr/libexec/apsd"]
        let resolver = ProgramResolver(environment: .init(
            path: { paths[$0] }, responsiblePID: { _ in nil }, info: { _ in nil }
        ))
        #expect(resolver.program(for: process(1, start: 1), shortName: "apsd").name == "apsd")
        paths[1] = "/usr/bin/curl"
        #expect(resolver.program(for: process(1, start: 1), shortName: "apsd").name == "apsd")
        #expect(resolver.program(for: process(1, start: 2), shortName: "curl").name == "curl")
    }

    @Test("Процесс завершился до опознания: берём программу с тем же именем или только имя")
    func finished() {
        let resolver = resolver([1: "/usr/bin/curl"])
        let known = resolver.program(for: process(1), shortName: "curl")
        #expect(resolver.program(for: process(8, start: nil), shortName: "curl") == known)
        let unknown = resolver.program(for: process(9, start: nil), shortName: "wget")
        #expect(unknown.id == ProgramID("name:wget"))
        #expect(unknown.path == nil)
    }

    @Test("VPN-клиент узнаётся по типу расширения и по имени")
    func tunnelCarriers() {
        let resolver = resolver([
            1: Self.wireGuard + "/Contents/PlugIns/WireGuardNetworkExtension.appex/Contents/MacOS/WireGuardNetworkExtension",
            2: Self.wireGuard + "/Contents/MacOS/WireGuard",
            3: "/Applications/GlobalProtect.app/Contents/Resources/PanGPS",
        ])
        #expect(resolver.program(for: process(1), shortName: "WireGuardNetwo").isTunnelCarrier)
        #expect(!resolver.program(for: process(2), shortName: "WireGuard").isTunnelCarrier)
        #expect(resolver.program(for: process(3), shortName: "PanGPS").isTunnelCarrier)
    }
}
