import Foundation
import Testing
@testable import NodeNookCore

@Suite("Public maintenance authorization and readback")
struct PublicMaintenanceTests {
    @Test func authorizationIsBoundToTargetIdentityActionAndExpiry() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let grant = MaintenanceAuthorization(targetID: "server-a:22:root", hostKey: "SHA256:synthetic", action: .setTimezoneUTC, expiresAt: now.addingTimeInterval(120))
        let command = try PublicServerMaintenance.writeCommand(action: .setTimezoneUTC, authorization: grant, targetID: grant.targetID, hostKey: grant.hostKey, now: now)
        #expect(command.contains("sudo -n python3 -I -c"))
        for (target, host, action, date) in [
            ("server-b", grant.hostKey, MaintenanceAction.setTimezoneUTC, now),
            (grant.targetID, "SHA256:changed", .setTimezoneUTC, now),
            (grant.targetID, grant.hostKey, .enableBBR, now),
            (grant.targetID, grant.hostKey, .setTimezoneUTC, now.addingTimeInterval(121)),
            (grant.targetID, grant.hostKey, .setTimezoneUTC, now.addingTimeInterval(-400))
        ] {
            #expect(throws: (any Error).self) {
                try PublicServerMaintenance.writeCommand(action: action, authorization: grant, targetID: target, hostKey: host, now: date)
            }
        }
    }

    @Test func inspectionParsesSyntheticLinuxStateAndReportsUnavailableServices() throws {
        let output = try python(#"""
import ast,sys,types
source=sys.stdin.read();tree=ast.parse(source)
nodes=[n for n in tree.body if isinstance(n,ast.FunctionDef) and n.name=='inspect']
class Path:
 def __init__(self,p):self.p=p
 def read_text(self):return {
 '/etc/os-release':'ID=ubuntu\nPRETTY_NAME="Ubuntu 24.04 LTS"\n',
 '/proc/meminfo':'MemTotal: 2048000 kB\nMemAvailable: 1024000 kB\n',
 '/proc/cpuinfo':'model name : Synthetic CPU\n',
 '/proc/swaps':'Filename Type Size Used Priority\n/swapfile file 1048576 0 -2\n',
 '/proc/uptime':'3600.5 7200\n',
 '/proc/loadavg':'0.10 0.20 0.30 1/100 123\n'}[self.p]
state={'sys':types.SimpleNamespace(platform='linux'),'pathlib':types.SimpleNamespace(Path=Path),'shutil':types.SimpleNamespace(disk_usage=lambda p:types.SimpleNamespace(total=1000,free=400),which=lambda p:'/usr/bin/'+p),'os':types.SimpleNamespace(cpu_count=lambda:2),'json':__import__('json'),'re':__import__('re'),'optional':lambda args:'unknown / permission denied or unavailable','run':lambda args: (_ for _ in ()).throw(RuntimeError('tool unavailable'))}
exec(compile(ast.Module(body=nodes,type_ignores=[]),'fixed-inspection','exec'),state)
value=state['inspect']()
assert value['ntpSynchronized'] is None
assert value['interfaceQueue']=='unknown / unavailable'
print(state['json'].dumps(dict(schema=1,success=True,outcome='read',snapshot=value)))
"""#, source: PublicServerMaintenance.source)
        let reply = try PublicMaintenanceReply.decode(output)
        #expect(reply.success)
        #expect(reply.snapshot?.os == "Ubuntu 24.04 LTS")
        #expect(reply.snapshot?.cpu == "Synthetic CPU")
        #expect(reply.snapshot?.memoryTotalBytes == 2_097_152_000)
        #expect(reply.snapshot?.swapBytes == 1_073_741_824)
        #expect(reply.snapshot?.uptimeSeconds == 3600.5)
        #expect(reply.snapshot?.ntpSynchronized == nil)
        #expect(reply.snapshot?.firewall.contains("unknown") == true)
        var envelope = try #require(JSONSerialization.jsonObject(with: output) as? [String: Any])
        let original = try #require(envelope["snapshot"] as? [String: Any])
        for field in ["cpuCount", "memoryTotalBytes", "memoryAvailableBytes", "diskTotalBytes", "diskAvailableBytes", "uptimeSeconds", "swapBytes"] {
            var changed = original; changed[field] = -1
            envelope["snapshot"] = changed
            let invalid = try JSONSerialization.data(withJSONObject: envelope)
            #expect(throws: (any Error).self) { try PublicMaintenanceReply.decode(invalid) }
        }
        var incomplete = original; incomplete.removeValue(forKey: "cpu")
        envelope["snapshot"] = incomplete
        let missing = try JSONSerialization.data(withJSONObject: envelope)
        #expect(throws: (any Error).self) { try PublicMaintenanceReply.decode(missing) }
        envelope["snapshot"] = original; envelope["outcome"] = "unknown"
        let inconsistent = try JSONSerialization.data(withJSONObject: envelope)
        #expect(throws: (any Error).self) { try PublicMaintenanceReply.decode(inconsistent) }
    }

    @Test func partialWriteReadsBackWithoutRetryAndExpiredGrantNeverWrites() throws {
        _ = try python(#"""
import ast,sys,time,json,types,io,contextlib
source=sys.stdin.read();tree=ast.parse(source)
nodes=[n for n in tree.body if isinstance(n,ast.FunctionDef) and n.name=='main']
calls=[]
def inspect():calls.append('read');return {'observed':'actual-state'}
def apply(action):calls.append('write');raise RuntimeError('interrupted-after-partial-effect')
env=dict(inspect=inspect,apply=apply,verify=lambda *a:False,os=types.SimpleNamespace(geteuid=lambda:0),time=time,json=json)
exec(compile(ast.Module(body=nodes,type_ignores=[]),'fixed-main','exec'),env)
def execute(request):
 out=io.StringIO()
 with contextlib.redirect_stdout(out):env['main'](request)
 return json.loads(out.getvalue())
result=execute(dict(action='enableBBR',expiresAt=time.time()+60))
assert result['success'] is False and result['outcome']=='unknown'
assert calls==['read','write','read'] and result['snapshot']['observed']=='actual-state'
calls.clear()
result=execute(dict(action='enableBBR',expiresAt=time.time()-1))
assert result['outcome']=='rejected' and calls==['read']
calls.clear()
result=execute(dict(action='arbitrary',expiresAt=time.time()+60))
assert result['outcome']=='rejected' and calls==['read']
"""#, source: PublicServerMaintenance.source)
    }

    @Test func generatedCommandsHaveValidShellSyntax() throws {
        let now = Date()
        let grant = MaintenanceAuthorization(targetID: "synthetic", hostKey: "SHA256:fixture", action: .enableBBR, expiresAt: now.addingTimeInterval(60))
        let write = try PublicServerMaintenance.writeCommand(action: .enableBBR, authorization: grant, targetID: grant.targetID, hostKey: grant.hostKey, now: now)
        for command in [PublicServerMaintenance.readCommand, write] {
            let process = Process(), input = Pipe()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = ["-n"]
            process.standardInput = input
            try process.run()
            try input.fileHandleForWriting.write(contentsOf: Data(command.utf8))
            try input.fileHandleForWriting.close()
            process.waitUntilExit()
            #expect(process.terminationStatus == 0)
        }
    }

    @Test func malformedAndOversizedRepliesAreRejected() throws {
        #expect(throws: (any Error).self) { try PublicMaintenanceReply.decode(Data(repeating: 32, count: 131073)) }
        #expect(throws: (any Error).self) { try PublicMaintenanceReply.decode(Data(#"{"schema":2,"success":true,"outcome":"confirmed"}"#.utf8)) }
        #expect(throws: (any Error).self) { try PublicMaintenanceReply.decode(Data(#"{"schema":1,"success":true,"outcome":"confirmed"}"#.utf8)) }
    }

    private func python(_ script: String, source: String) throws -> Data {
        let process = Process(), input = Pipe(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = ["-I", "-c", script]
        process.standardInput = input; process.standardOutput = output
        try process.run()
        try input.fileHandleForWriting.write(contentsOf: Data(source.utf8)); try input.fileHandleForWriting.close()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
        return data
    }
}
