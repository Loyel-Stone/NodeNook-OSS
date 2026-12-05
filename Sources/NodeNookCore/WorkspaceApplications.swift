import Foundation

public struct WorkspaceBookmark: Identifiable, Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case command, panel, service }
    public var id = UUID()
    public var kind: Kind
    public var name: String
    public var value: String
    public var notes: String = ""
    public var panelID: UUID?

    public init(kind: Kind, name: String, value: String, notes: String = "") {
        self.kind = kind
        self.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        self.value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        self.notes = notes.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func validate() throws {
        guard !name.isEmpty, name.utf8.count <= 128, notes.utf8.count <= 1024,
              !name.utf8.contains(0), !notes.utf8.contains(0) else {
            throw NodeNookError.configuration(L10n.text("请输入名称，并缩短过长的备注。"))
        }
        switch kind {
        case .command:
            guard value.utf8.count <= 8192 else { throw NodeNookError.responseTooLarge }
            try PublicSSHLaunch.validateCommand(value)
        case .panel:
            _ = try panelURL()
        case .service:
            guard WorkspaceApplication.isUnit(value) else {
                throw NodeNookError.configuration(L10n.text("请输入有效的 systemd 服务单元。"))
            }
        }
    }

    public func panelURL() throws -> URL {
        let target = try NetworkDiagnosticTarget(url: value, authorized: true)
        guard let url = URL(string: target.url) else { throw NodeNookError.invalidResponse }
        return url
    }
}

public struct WorkspaceApplication: Codable, Identifiable, Sendable {
    public let unit: String
    public let description: String?
    public let installation: String?
    public let active: String?
    public let baotaEvidence: Bool?
    public var id: String { unit }
    public var label: String { String(unit.dropLast(".service".count)) }

    /// Recognize well-known systemd unit names only after inventory observes them.
    public var productName: String? {
        switch unit {
        case "docker.service": "Docker Engine"
        case "nginx.service": "Nginx"
        case "apache2.service", "httpd.service": "Apache HTTP Server"
        case "caddy.service", "caddy-api.service": "Caddy"
        case "mysql.service", "mysqld.service": "MySQL"
        case "mariadb.service": "MariaDB"
        case "postgresql.service": "PostgreSQL"
        case let name where name.hasPrefix("postgresql@"): "PostgreSQL (\(label))"
        case "redis.service", "redis-server.service": "Redis"
        case "certbot.service", "certbot-renew.service", "snap.certbot.renew.service": "Certbot"
        case "portainer.service": "Portainer"
        case "1panel.service": "1Panel"
        case "1panel-core.service": "1Panel Core"
        case "1panel-agent.service": "1Panel Agent"
        case "bt-panel.service", "baota.service": "BaoTa Panel"
        case "bt.service" where baotaEvidence == true: "BaoTa Panel"
        default: nil
        }
    }

    public static func isUnit(_ value: String) -> Bool {
        value.utf8.count <= 200 && value.range(of: "^[A-Za-z0-9][A-Za-z0-9_.@-]*\\.service$", options: .regularExpression) != nil
            && !value.hasSuffix("@.service")
    }
}

public struct WorkspaceApplicationCatalog: Codable, Sendable {
    public let units: [WorkspaceApplication]
    public let loadedInventoryAvailable: Bool
    public let installedInventoryAvailable: Bool
    public let truncated: Bool

    static func decode(_ response: Data) throws -> Self {
        guard response.count <= 131072 else { throw NodeNookError.responseTooLarge }
        let catalog = try JSONDecoder().decode(Self.self, from: response)
        guard catalog.units.count <= 320, catalog.units.allSatisfy({ WorkspaceApplication.isUnit($0.unit) }),
              Set(catalog.units.map(\.unit)).count == catalog.units.count else { throw NodeNookError.invalidResponse }
        return catalog
    }

    // Use systemd's installed-unit and loaded-unit views. Avoid filesystem inventory or executing application binaries.
    static let command = PublicServerMaintenance.command(source: #"""
# NodeNook workspace application inventory
import json,os,re,subprocess
def rows(verb):
    try:
        result=subprocess.run(['systemctl',verb,'--type=service','--all','--no-pager','--output=json'],
            stdout=subprocess.PIPE,stderr=subprocess.DEVNULL,timeout=15,check=True)
        value=json.loads(result.stdout)
        return value if isinstance(value,list) else None
    except (OSError,ValueError,subprocess.SubprocessError):
        return None
def admissible(unit):
    return isinstance(unit,str) and len(unit)<=200 and not unit.endswith('@.service') and re.fullmatch(r'[A-Za-z0-9][A-Za-z0-9_.@-]*\.service',unit)
def short(value):
    return value[:120] if isinstance(value,str) else None
installed=rows('list-unit-files')
loaded=rows('list-units')
units={}
for row in installed or []:
    unit=row.get('unit_file')
    state=row.get('state')
    if admissible(unit) and state!='alias':
        units[unit]=dict(unit=unit,installation=short(state))
for row in loaded or []:
    unit=row.get('unit')
    if admissible(unit) and row.get('load')=='loaded':
        units.setdefault(unit,dict(unit=unit)).update(active=short(row.get('active')),description=short(row.get('description')))
if 'bt.service' in units:
    units['bt.service']['baotaEvidence']=os.path.isfile('/www/server/panel/BT-Panel')
items=sorted(units.values(),key=lambda row:(row.get('active')!='active', row['unit']))
print(json.dumps(dict(units=items[:320],loadedInventoryAvailable=loaded is not None,
    installedInventoryAvailable=installed is not None,truncated=len(items)>320),ensure_ascii=False))
"""#, privileged: false)
}

public struct WorkspaceServiceDetails {
    private let values: [String: String]
    public init(status: String?) {
        var result: [String: String] = [:]
        for line in (status ?? "").split(whereSeparator: \.isNewline) {
            let pair = line.split(separator: "=", maxSplits: 1)
            if pair.count == 2, result[String(pair[0])] == nil { result[String(pair[0])] = String(pair[1]) }
        }
        values = result
    }
    public var load: String? { values["LoadState"] }
    public var active: String? { values["ActiveState"] }
    public var substate: String? { values["SubState"] }
    public var boot: String? { values["UnitFileState"] }
    public var version: String? { values["PackageVersion"] }
    public var processID: Int? { values["MainPID"].flatMap(Int.init).flatMap { $0 > 0 ? $0 : nil } }
    public var memoryBytes: Int64? { values["MemoryCurrent"].flatMap(Int64.init) }
    public var cpuNanoseconds: UInt64? { values["CPUUsageNSec"].flatMap(UInt64.init).flatMap { $0 == .max ? nil : $0 } }

    public func listeners(in inventory: ServerNetworkInventory?) -> [NetworkListener] {
        guard let pid = processID, let inventory else { return [] }
        return inventory.listeners.filter {
            $0.process?.range(of: "\\bpid=\(pid)(?=[,\\)])", options: .regularExpression) != nil
        }
    }
}
