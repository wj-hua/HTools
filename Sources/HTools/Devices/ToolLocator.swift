import Foundation

enum ToolLocator {
    static func adb() -> URL? {
        locate(
            named: "adb",
            extraCandidates: [
                "~/Library/Android/sdk/platform-tools/adb",
                "~/Android/Sdk/platform-tools/adb"
            ]
        )
    }

    static func hdc() -> URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let environment = ProcessInfo.processInfo.environment
        if let explicitPath = environment["HDC_PATH"], isExecutable(explicitPath) {
            return URL(fileURLWithPath: explicitPath)
        }
        let sdkRoots = [
            environment["HARMONYOS_SDK_HOME"],
            environment["DEVECO_SDK_HOME"]
        ].compactMap { $0 }
        let environmentCandidates = sdkRoots.flatMap { root in
            ["\(root)/hdc", "\(root)/toolchains/hdc"]
        } + versionedToolCandidates(in: sdkRoots, tool: "hdc")
        let installedSDKCandidates = versionedToolCandidates(
            in: [
                "\(home)/Library/Huawei/Sdk/openharmony",
                "\(home)/Library/Huawei/Sdk/hmscore"
            ],
            tool: "hdc"
        )
        if let environmentSDKTool = environmentCandidates.first(where: isExecutable) {
            return URL(fileURLWithPath: environmentSDKTool)
        }
        if let pathTool = locate(named: "hdc") {
            return pathTool
        }
        let fallbackCandidates = [
            "/Applications/DevEco-Studio.app/Contents/sdk/default/openharmony/toolchains/hdc"
        ] + installedSDKCandidates
        guard let fallback = fallbackCandidates.first(where: isExecutable) else { return nil }
        return URL(fileURLWithPath: fallback)
    }

    static func ffmpeg() -> URL? {
        locate(named: "ffmpeg")
    }

    static func zstd() -> URL? {
        locate(named: "zstd")
    }

    static func bundletool() -> URL? {
        locate(named: "bundletool")
    }

    static func git() -> URL? {
        locate(named: "git")
    }

    static func sevenZip() -> URL? {
        locate(named: "7zz") ?? locate(named: "7z")
    }

    static func zipalign() -> URL? {
        androidBuildTool(named: "zipalign") ?? locate(named: "zipalign")
    }

    static func apksigner() -> URL? {
        androidBuildTool(named: "apksigner") ?? locate(named: "apksigner")
    }

    static func aapt2() -> URL? {
        androidBuildTool(named: "aapt2") ?? androidBuildTool(named: "aapt") ?? locate(named: "aapt2") ?? locate(named: "aapt")
    }

    static func java() -> URL? {
        jdkTool(named: "java") ?? locate(named: "java")
    }

    static func keytool() -> URL? {
        jdkTool(named: "keytool") ?? locate(named: "keytool")
    }

    static func apkInspector() ->(url: URL, kind: APKInspectorKind)? {
        for root in androidSDKRoots() {
            let analyzerPaths = [
                "\(root)/cmdline-tools/latest/bin/apkanalyzer",
                "\(root)/tools/bin/apkanalyzer"
            ]
            if let path = analyzerPaths.first(where: isExecutable) {
                return (URL(fileURLWithPath: path), .apkanalyzer)
            }

            let buildTools = URL(fileURLWithPath: root).appendingPathComponent("build-tools")
            if let versions = try? FileManager.default.contentsOfDirectory(
                at: buildTools,
                includingPropertiesForKeys: nil
            ) {
                for version in versions.sorted(by: { $0.lastPathComponent.compare($1.lastPathComponent, options: .numeric) == .orderedDescending }) {
                    for tool in ["aapt2", "aapt"] {
                        let candidate = version.appendingPathComponent(tool).path
                        if isExecutable(candidate) {
                            return (URL(fileURLWithPath: candidate), .aapt)
                        }
                    }
                }
            }
        }
        return nil
    }

    private static func androidSDKRoots() -> [String] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return [
            ProcessInfo.processInfo.environment["ANDROID_SDK_ROOT"],
            ProcessInfo.processInfo.environment["ANDROID_HOME"],
            "\(home)/Library/Android/sdk",
            "\(home)/Android/Sdk"
        ].compactMap { $0 }
    }

    private static func androidBuildTool(named name: String) -> URL? {
        for root in androidSDKRoots() {
            let buildTools = URL(fileURLWithPath: root).appendingPathComponent("build-tools")
            guard let versions = try? FileManager.default.contentsOfDirectory(
                at: buildTools,
                includingPropertiesForKeys: nil
            ) else { continue }
            for version in versions.sorted(by: { $0.lastPathComponent.compare($1.lastPathComponent, options: .numeric) == .orderedDescending }) {
                let candidate = version.appendingPathComponent(name).path
                if isExecutable(candidate) {
                    return URL(fileURLWithPath: candidate)
                }
            }
        }
        return nil
    }

    private static func jdkTool(named name: String) -> URL? {
        let env = ProcessInfo.processInfo.environment
        if let javaHome = env["JAVA_HOME"], !javaHome.isEmpty {
            let candidate = "\(javaHome)/bin/\(name)"
            if isExecutable(candidate) {
                return URL(fileURLWithPath: candidate)
            }
        }
        let jvmDir = "/Library/Java/JavaVirtualMachines"
        if let jvms = try? FileManager.default.contentsOfDirectory(atPath: jvmDir) {
            for jvm in jvms.sorted(by: { $0.compare($1, options: .numeric) == .orderedDescending }) {
                let candidate = "\(jvmDir)/\(jvm)/Contents/Home/bin/\(name)"
                if isExecutable(candidate) {
                    return URL(fileURLWithPath: candidate)
                }
            }
        }
        let homebrewRoots = ["/opt/homebrew/opt", "/usr/local/opt"]
        for optDir in homebrewRoots {
            if let entries = try? FileManager.default.contentsOfDirectory(atPath: optDir) {
                for entry in entries.filter({ $0.hasPrefix("openjdk") }).sorted(by: >) {
                    let candidate = "\(optDir)/\(entry)/bin/\(name)"
                    if isExecutable(candidate) {
                        return URL(fileURLWithPath: candidate)
                    }
                }
            }
        }
        return nil
    }

    private static func locate(named name: String, extraCandidates: [String] = []) -> URL? {
        let environment = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let pathCandidates = (environment["PATH"] ?? "")
            .split(separator: ":")
            .map { "\($0)/\(name)" }
        let standardCandidates = [
            "/opt/homebrew/bin/\(name)",
            "/usr/local/bin/\(name)",
            "/usr/bin/\(name)"
        ]
        let expandedExtras = extraCandidates.map {
            $0.replacingOccurrences(of: "~", with: home, options: [.anchored])
        }
        guard let path = (expandedExtras + pathCandidates + standardCandidates).first(where: isExecutable) else {
            return nil
        }
        return URL(fileURLWithPath: path)
    }

    private static func versionedToolCandidates(in roots: [String], tool: String) -> [String] {
        roots.flatMap { root in
            guard let versions = try? FileManager.default.contentsOfDirectory(atPath: root) else {
                return [String]()
            }
            return versions
                .sorted { $0.compare($1, options: .numeric) == .orderedDescending }
                .map { "\(root)/\($0)/toolchains/\(tool)" }
        }
    }

    private static func isExecutable(_ path: String) -> Bool {
        FileManager.default.isExecutableFile(atPath: path)
    }
}

enum APKInspectorKind {
    case apkanalyzer
    case aapt
}
