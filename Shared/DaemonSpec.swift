import Foundation

/// Describes a launchd job the helper may install.
///
/// The helper builds the plist itself from this description, after validating it, so the app
/// never hands it an arbitrary property list.
struct DaemonSpec: Codable, Sendable, Equatable {
    var label: String
    var programArguments: [String]
    var userName: String? = nil
    var groupName: String? = nil
    var workingDirectory: String? = nil
    var environment: [String: String] = [:]
    var keepAlive = true
    var runAtLoad = true
    /// Runs the job on a schedule (launchd's StartCalendarInterval), e.g. ["Hour": 3, "Minute": 17].
    var calendarInterval: [String: Int]? = nil
    /// Runs the job every this many seconds (launchd's StartInterval).
    var startInterval: Int? = nil

    static let calendarRanges: [String: ClosedRange<Int>] = [
        "Minute": 0...59, "Hour": 0...23, "Day": 1...31, "Weekday": 0...7, "Month": 1...12,
    ]

    /// Programs must live somewhere a package manager or the OS put them.
    static let allowedExecutablePrefixes = [
        "/opt/homebrew/", "/usr/local/", "/usr/sbin/", "/usr/bin/", "/usr/libexec/", "/bin/", "/sbin/",
        MSConstants.appsRootDirectory + "/",
    ]

    static func plistPath(for label: String) -> String { "\(MSConstants.launchDaemonsDirectory)/\(label).plist" }
    static func logPath(for label: String) -> String { "\(MSConstants.logsDirectory)/\(label).log" }

    var plistPath: String { Self.plistPath(for: label) }
    var logPath: String { Self.logPath(for: label) }

    static func validate(label: String) throws {
        let prefix = NSRegularExpression.escapedPattern(for: MSConstants.managedLabelPrefix)
        let pattern = "^\(prefix)[a-z0-9][a-z0-9.-]{0,62}$"
        guard label.range(of: pattern, options: .regularExpression) != nil, !label.contains("..") else {
            throw MacServError("“\(label)” isn't a valid MacServ service label.")
        }
    }

    func validate() throws {
        try Self.validate(label: label)

        guard let executable = programArguments.first else {
            throw MacServError("No program given for \(label).")
        }
        guard PathPolicy.isCleanAbsolutePath(executable),
              Self.allowedExecutablePrefixes.contains(where: { executable.hasPrefix($0) }) else {
            throw MacServError("“\(executable)” isn't in a location MacServ is allowed to run programs from.")
        }
        if let workingDirectory, !PathPolicy.isCleanAbsolutePath(workingDirectory) {
            throw MacServError("“\(workingDirectory)” isn't a clean absolute path.")
        }
        for name in [userName, groupName].compactMap({ $0 }) {
            guard name.range(of: #"^[_A-Za-z][_A-Za-z0-9.-]{0,31}$"#, options: .regularExpression) != nil else {
                throw MacServError("“\(name)” isn't a valid user or group name.")
            }
        }
        for (key, value) in calendarInterval ?? [:] {
            guard let range = Self.calendarRanges[key], range.contains(value) else {
                throw MacServError("“\(key) = \(value)” isn't a valid schedule for \(label).")
            }
        }
        if let startInterval, !(60...31_536_000).contains(startInterval) {
            throw MacServError("\(label) must repeat every minute to every year.")
        }
        for key in environment.keys {
            guard key.range(of: #"^[A-Za-z_][A-Za-z0-9_]*$"#, options: .regularExpression) != nil,
                  !key.hasPrefix("DYLD_") else {
                throw MacServError("The environment variable “\(key)” isn't allowed.")
            }
        }
    }

    func propertyList() -> [String: Any] {
        var plist: [String: Any] = [
            "Label": label,
            "ProgramArguments": programArguments,
            "RunAtLoad": runAtLoad,
            "KeepAlive": keepAlive,
            "StandardOutPath": logPath,
            "StandardErrorPath": logPath,
        ]
        if let userName { plist["UserName"] = userName }
        if let groupName { plist["GroupName"] = groupName }
        if let workingDirectory { plist["WorkingDirectory"] = workingDirectory }
        if !environment.isEmpty { plist["EnvironmentVariables"] = environment }
        if let calendarInterval, !calendarInterval.isEmpty { plist["StartCalendarInterval"] = calendarInterval }
        if let startInterval { plist["StartInterval"] = startInterval }
        return plist
    }

    func plistData() throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: propertyList(), format: .xml, options: 0)
    }
}
