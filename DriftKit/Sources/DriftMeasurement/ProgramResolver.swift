import DriftCore
import Foundation

/// Узнаёт по процессу программу: имя, путь, bundle ID, основное приложение.
final class ProgramResolver {
    typealias PropertyList = [String: Any]

    /// Источники данных о системе. В тестах подменяются.
    struct Environment {
        var path: (Int32) -> String? = ProcessInfoReader.path
        var responsiblePID: (Int32) -> Int32? = ProcessInfoReader.responsiblePID
        /// Info.plist по пути к пакету.
        var info: (String) -> PropertyList? = { bundle in
            // Bundle не используем: он навсегда остаётся в памяти.
            CFBundleCopyInfoDictionaryInDirectory(URL(filePath: bundle) as CFURL) as? PropertyList
        }
    }

    private struct Cached {
        let instance: ProcessInstance
        let program: Program
    }

    private let environment: Environment
    private var byPID: [Int32: Cached] = [:]
    /// Последняя программа с таким (обрезанным) именем: для процессов, которые успели завершиться.
    private var byShortName: [String: Program] = [:]

    init(environment: Environment = Environment()) {
        self.environment = environment
    }

    func program(for process: ProcessInstance, shortName: String) -> Program {
        if let cached = byPID[process.pid], cached.instance == process { return cached.program }
        guard process.startTime != nil, let path = environment.path(process.pid) else {
            return byShortName[shortName] ?? Self.unidentified(shortName)
        }
        let program = describe(path: path, pid: process.pid, shortName: shortName)
        if byPID.count > 2000 { byPID.removeAll() }
        byPID[process.pid] = Cached(instance: process, program: program)
        byShortName[shortName] = program
        return program
    }

    private static func unidentified(_ name: String) -> Program {
        let id = ProgramID("name:\(name)")
        return Program(
            id: id, name: name, path: nil, bundleID: nil,
            group: ProgramGroup(id: id, name: name, path: nil), kind: .tool, isTunnelCarrier: false
        )
    }

    private func describe(path rawPath: String, pid: Int32, shortName: String) -> Program {
        let path = Self.canonical(rawPath)
        let bundles = Self.bundles(in: path)
        let inner = bundles.last
        let innerInfo = inner.flatMap(environment.info)
        let bundleID = innerInfo?["CFBundleIdentifier"] as? String
        let executable = String(path[path.index(after: path.lastIndex(of: "/") ?? path.startIndex)...])

        var name = shortName
        if let inner, innerInfo != nil {
            name = Self.displayName(bundle: inner, info: innerInfo)
        } else if shortName.utf8.count >= 15 {
            // Имя могло быть обрезано, а имя файла полное.
            name = executable
        }

        let group: ProgramGroup?
        if Self.isSimulatorSystem(path) {
            group = Self.simulator
        } else if let app = bundles.first(where: { $0.hasSuffix(".app") }) {
            group = self.group(app: app)
        } else if inner?.hasSuffix(".xpc") == true, Self.isSystem(path),
                  let owner = environment.responsiblePID(pid).flatMap(environment.path),
                  let app = Self.bundles(in: Self.canonical(owner)).first(where: { $0.hasSuffix(".app") }) {
            // Сетью Safari и других программ на WebKit занимается общий системный процесс.
            group = self.group(app: app)
        } else {
            group = nil
        }

        let id: ProgramID
        if let group, group.path == nil || inner != group.path {
            // Помощник: внутри приложения его имя не меняется при обновлениях, в отличие от пути.
            id = ProgramID("\(group.id)/\(bundleID ?? executable)")
        } else if let group {
            let main = innerInfo?["CFBundleExecutable"] as? String
            id = main == nil || main == executable ? group.id : ProgramID("\(group.id)/\(executable)")
            if id != group.id { name = executable }
        } else {
            id = ProgramID(bundleID ?? path)
        }

        let kind: ProgramKind = if let app = group?.path, !Self.isHiddenSystemApp(app) {
            .app
        } else {
            Self.isSystem(path) ? .system : .tool
        }
        return Program(
            id: id,
            name: name,
            path: path,
            bundleID: bundleID,
            group: group ?? ProgramGroup(id: id, name: name, path: inner ?? path),
            kind: kind,
            isTunnelCarrier: TunnelCarrier.matches(executable: executable, info: innerInfo)
        )
    }

    private func group(app: String) -> ProgramGroup {
        let info = environment.info(app)
        return ProgramGroup(
            id: ProgramID(info?["CFBundleIdentifier"] as? String ?? app),
            name: Self.displayName(bundle: app, info: info),
            path: app
        )
    }

    /// Имя файла приложения: именно его пользователь видит в Finder.
    private static func displayName(bundle: String, info: PropertyList?) -> String {
        let file = String(bundle[bundle.index(after: bundle.lastIndex(of: "/") ?? bundle.startIndex)...])
        let bare = file.lastIndex(of: ".").map { String(file[..<$0]) } ?? file
        if bundle.hasSuffix(".app") { return bare }
        for key in ["CFBundleDisplayName", "CFBundleName"] {
            if let name = info?[key] as? String, !name.isEmpty { return name }
        }
        return bare
    }

    /// Пакеты на пути к файлу, от внешнего к внутреннему.
    static func bundles(in path: String) -> [String] {
        let extensions = [".app", ".appex", ".xpc", ".systemextension"]
        var result: [String] = []
        var index = path.startIndex
        while let slash = path[index...].dropFirst().firstIndex(of: "/") {
            let prefix = path[..<slash]
            if extensions.contains(where: prefix.hasSuffix) { result.append(String(prefix)) }
            index = slash
        }
        return result
    }

    /// Safari и часть системы лежат на отдельном томе с меняющейся точкой подключения.
    private static func canonical(_ path: String) -> String {
        for prefix in ["/System/Volumes/Preboot/Cryptexes/App", "/System/Cryptexes/App", "/System/Volumes/Data"]
        where path.hasPrefix(prefix + "/") {
            let rest = String(path.dropFirst(prefix.count))
            return rest == "/System/Applications/Safari.app" || rest.hasPrefix("/System/Applications/Safari.app/")
                ? String(rest.dropFirst("/System".count)) : rest
        }
        return path
    }

    private static func isSystem(_ path: String) -> Bool {
        if isSimulatorSystem(path) { return true }
        if path.hasPrefix("/usr/local/") { return false }
        return ["/System/", "/usr/", "/bin/", "/sbin/", "/Library/Apple/"].contains(where: path.hasPrefix)
    }

    /// Система внутри симулятора iOS. Её процессы называются так же, как процессы Mac, и bundle ID у них те же,
    /// поэтому они собраны в свою группу и не смешиваются с настоящими.
    private static func isSimulatorSystem(_ path: String) -> Bool { path.contains(".simruntime/") }

    private static let simulator = ProgramGroup(id: ProgramID("simulator-system"), name: "Simulator", path: nil)

    /// Служебные «приложения» вроде CoreServices пользователь сам не запускает.
    private static func isHiddenSystemApp(_ app: String) -> Bool {
        isSimulatorSystem(app) || (isSystem(app) && !app.hasPrefix("/System/Applications/"))
    }
}

/// Узнаёт VPN-клиенты.
enum TunnelCarrier {
    /// Клиенты без системного расширения. Свойства туннеля чужого процесса без root не прочитать.
    private static let executables: Set<String> = [
        "PanGPS", "openvpn", "wireguard-go", "boringtun", "boringtun-cli", "tailscaled", "tun2socks",
        "vpnagentd", "acvpnagent", "racoon", "openconnect", "xray", "v2ray", "sing-box", "mihomo", "clash",
        "clash-meta", "verge-mihomo", "ss-local", "amneziawg-go", "charon-xpc", "zerotier-one", "warp-svc",
        "CloudflareWARP", "NEIKEv2Provider",
    ]

    static func matches(executable: String, info: ProgramResolver.PropertyList?) -> Bool {
        if executables.contains(executable) { return true }
        let tunnel = "com.apple.networkextension.packet-tunnel"
        if let network = info?["NetworkExtension"] as? ProgramResolver.PropertyList,
           let providers = network["NEProviderClasses"] as? ProgramResolver.PropertyList {
            return providers.keys.contains(tunnel)
        }
        let appExtension = info?["NSExtension"] as? ProgramResolver.PropertyList
        return appExtension?["NSExtensionPointIdentifier"] as? String == tunnel
    }
}
