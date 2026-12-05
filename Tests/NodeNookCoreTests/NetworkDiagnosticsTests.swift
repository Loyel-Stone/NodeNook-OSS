import Foundation
import Testing
@testable import NodeNookCore

@Suite("Read-only server network and service diagnostics")
struct NetworkDiagnosticsTests {
    @Test func targetsRequireScopeAndRejectCredentialOrShellAmbiguity() throws {
        #expect(try NetworkDiagnosticTarget(url: "HTTPS://example.com/", authorized: true).url == "https://example.com/")
        for value in ["https://example.com/", "http://127.0.0.1:8080/health", "https://[2001:db8::1]:8443/"] {
            let target = try NetworkDiagnosticTarget(url: value, authorized: true)
            #expect(!target.url.isEmpty)
        }
        for value in ["https://example.com/?token=secret", "https://user:password@example.com/", "file:///etc/passwd", "https://example.com/#fragment", "https://example.com:0/", "https://example.com/\nreboot", "https://example.com/ bad", "example.com"] {
            #expect(throws: (any Error).self) { try NetworkDiagnosticTarget(url: value, authorized: true) }
        }
        #expect(throws: (any Error).self) { try NetworkDiagnosticTarget(url: "https://example.com/", authorized: false) }
        #expect(throws: (any Error).self) { try NetworkDiagnosticTarget(url: "https://example.com/" + String(repeating: "a", count: 2049), authorized: true) }
    }

    @Test func inventoryPreservesAddressFamiliesDefaultsAndUnknownListenerOwnership() throws {
        let result = try engine(#"""
sys=types.SimpleNamespace(platform='linux')
def json_command(args,warnings,label):
 if label=='interfaces':return [{'ifname':'eth0','operstate':'UP','addr_info':[{'family':'inet','local':'192.0.2.10','prefixlen':24},{'family':'inet6','local':'2001:db8::10','prefixlen':64}]}]
 if label=='IPv4 routes':return [{'dst':'default','gateway':'192.0.2.1','dev':'eth0','prefsrc':'192.0.2.10'}]
 return [{'dst':'::/0','gateway':'fe80::1','dev':'eth0'}]
run=lambda *a,**k:(0,'tcp LISTEN 0 128 0.0.0.0:22 0.0.0.0:*\nudp UNCONN 0 0 [::]:53 [::]:* users:(("dns",pid=10,fd=3))',False)
warp_state=lambda:dict(installation='unknown',version=None,serviceState='unknown',clientState='unknown',clientOutput=None,trafficEvidence='unknown')
access_state=lambda:dict(currentUser='synthetic',uid=1000,groups=['synthetic'],authorizedKeysState='unknown',keyFingerprints=[])
value=inventory()
assert value['interfaces'][0]['addresses']==['192.0.2.10/24','2001:db8::10/64']
assert len(value['routes'])==2 and all(row['isDefault'] for row in value['routes'])
assert value['routes'][0]['preferredSource']=='192.0.2.10'
assert value['listeners'][0]['process'] is None
assert value['listeners'][1]['transport']=='udp'
# Scope information is shown by the UI, not classified as a read failure.
assert not any('externally observed' in x for x in value['warnings'])
assert any('owners are unknown' in x for x in value['warnings'])
print(json.dumps(dict(schema=1,success=True,inventory=value)))
"""#)
        let reply = try PublicNetworkReply.decode(result)
        #expect(reply.inventory?.interfaces.first?.name == "eth0")
        #expect(reply.inventory?.routes.count == 2)
        #expect(reply.inventory?.listeners.count == 2)
    }

    @Test func warpOnlyReadsOfficialStatusAndNeverInfersTrafficOrInstallationAbsence() throws {
        _ = try engine(#"""
calls=[]
def run(args,**kwargs):
 calls.append(args)
 if args[0]=='systemctl':return (0,'LoadState=loaded\nActiveState=active\nSubState=running',False)
 if args[-1]=='--version':return (0,'warp-cli 2025.1.0',False)
 if args[-1]=='status':return (0,'Status update: Disconnected\nAccount: private-value-should-not-leave-host',False)
 return (1,'',False)
value=warp_state('/usr/bin/warp-cli')
assert value['installation']=='cliAvailable' and value['clientState']=='disconnected'
assert value['trafficEvidence'].startswith('unknown')
assert 'private-value' not in json.dumps(value)
assert calls==[['systemctl','show','warp-svc.service','-p','LoadState','-p','ActiveState','-p','SubState'],['/usr/bin/warp-cli','--version'],['/usr/bin/warp-cli','status']]
shutil=types.SimpleNamespace(which=lambda name:None)
run=lambda *a,**k:(None,'',False)
value=warp_state()
assert value['installation']=='unknown' and value['clientState']=='unknown'
assert value['version'] is None
run=lambda args,**k:(0,'Accept the application terms before using the client',False)
value=warp_state('/usr/bin/warp-cli')
assert value['clientState']=='unknown'
assert 'terms accepted' in value['clientOutput']
assert fingerprint_lines('256 SHA256:syntheticKEY user@example.invalid (ED25519)\ninvalid row')==['SHA256:syntheticKEY']
"""#)
    }

    @Test func verifiedTLSReportsCertificateAndHTTPWithoutBodyRedirectOrICMPClaims() throws {
        let data = try engine(#"""
class Channel:
 def __init__(self):self.sent=b'';self.closed=False
 def settimeout(self,value):pass
 def connect(self,address):self.address=address
 def getpeercert(self):return dict(subject=((('commonName','service.example'),),),issuer=((('commonName','Synthetic CA'),),),notBefore='Jan  1 00:00:00 2025 GMT',notAfter='Jan  1 00:00:00 2035 GMT')
 def sendall(self,data):self.sent=data
 def recv(self,size):return b'HTTP/1.1 302 Found\r\nLocation: https://other.example/\r\n\r\n'
 def close(self):self.closed=True
channel=Channel()
bounded_dns=lambda host,port:[(socket.AF_INET,socket.SOCK_STREAM,6,'',('192.0.2.20',port))]
socket.socket=lambda *a:channel
ssl.create_default_context=lambda:types.SimpleNamespace(wrap_socket=lambda sock,server_hostname:sock)
value=diagnostic('https://service.example:8443/health')
assert value['dns']['state']==value['tcp']['state']==value['tls']['state']==value['http']['state']=='passed'
assert value['certificate']['hostnameVerified'] is True and value['certificate']['daysRemaining']>0
assert value['httpStatus']==302 and value['connectedAddress']=='192.0.2.20'
assert channel.sent.startswith(b'HEAD /health HTTP/1.1\r\n') and b'Host: service.example:8443' in channel.sent
assert b'Authorization:' not in channel.sent and channel.closed
assert 'not ICMP or SSH' in value['tcp']['detail']
assert value['measuredFrom']=='server' and value['totalMilliseconds']>=0
print(json.dumps(dict(schema=1,success=True,diagnostic=value)))
"""#)
        let reply = try PublicNetworkReply.decode(data)
        #expect(reply.diagnostic?.certificate?.hostnameVerified == true)
        #expect(reply.diagnostic?.httpStatus == 302)
    }

    @Test func failuresStayAtTheirActualStageAndNeverDisableCertificateValidation() throws {
        _ = try engine(#"""
def fail_dns(*args):raise RuntimeError('synthetic dns')
bounded_dns=fail_dns
value=diagnostic('https://service.example/')
assert value['dns']['state']=='failed' and value['tcp']['state']=='notRun' and value['tls']['state']=='notRun'
bounded_dns=lambda host,port:[(socket.AF_INET,socket.SOCK_STREAM,6,'',('192.0.2.20',port))]
class Channel:
 def settimeout(self,value):pass
 def connect(self,address):pass
 def close(self):pass
channel=Channel();socket.socket=lambda *a:channel
contexts=[]
def context():
 contexts.append('default verified context')
 def handshake(*args,**kwargs):raise ssl.SSLCertVerificationError(1,'synthetic hostname mismatch')
 return types.SimpleNamespace(wrap_socket=handshake)
ssl.create_default_context=context
value=diagnostic('https://service.example/')
assert value['tcp']['state']=='passed' and value['tls']['state']=='failed' and value['http']['state']=='notRun'
assert value['certificate'] is None and contexts==['default verified context']
assert 'no insecure fallback' in value['tls']['detail']
# A valid status line alone is not a complete HTTP response.
channel.sendall=lambda data:None
chunks=iter([b'HTTP/1.1 200 OK\r\n',b''])
channel.recv=lambda size:next(chunks)
value=diagnostic('http://service.example/')
assert value['http']['state']=='failed' and value['httpStatus'] is None
assert value['tls']['state']=='notApplicable'
for target in ['http://example.com:0/','https://u:p@example.com/','https://example.com/?secret=value','file:///etc/passwd']:
 try:validate_target(target)
 except (ValueError,TypeError):pass
 else:raise AssertionError('unsafe remote target accepted')
"""#)
    }

    @Test func generatedCommandsDispatchOnceAndCarryOnlyValidatedTarget() throws {
        let target = try NetworkDiagnosticTarget(url: "https://service.example/health", authorized: true)
        let commands = [PublicNetworkDiagnostics.inventoryCommand, try PublicNetworkDiagnostics.diagnosticCommand(target: target)]
        let input = try JSONEncoder().encode(commands)
        _ = try python(#"""
import ast,json,shlex,sys,io,contextlib
commands=json.loads(sys.stdin.read())
for index,command in enumerate(commands):
 argv=shlex.split(command);assert argv[:3]==['python3','-I','-c']
 tree=ast.parse(argv[3]);seen=[]
 stub=ast.parse("def main(request):\n seen.append(request)\n print(json.dumps({'schema':1,'success':False}))").body[0]
 tree.body=[stub if isinstance(n,ast.FunctionDef) and n.name=='main' else n for n in tree.body]
 output=io.StringIO()
 with contextlib.redirect_stdout(output):exec(compile(tree,'generated-network-command','exec'),{'seen':seen})
 assert len(seen)==1 and len(output.getvalue().splitlines())==1
 assert seen[0]['operation']==('inventory' if index==0 else 'diagnostic')
 if index:assert seen[0]['url']=='https://service.example/health'
"""#, input: input)
    }

    @Test func malformedOversizedAndInconsistentTimingsAreRejected() throws {
        #expect(throws: (any Error).self) { try PublicNetworkReply.decode(Data(repeating: 0, count: 131073)) }
        #expect(throws: (any Error).self) { try PublicNetworkReply.decode(Data(#"{"schema":2,"success":true}"#.utf8)) }
        let report: [String: Any] = ["schema": 1, "success": true, "diagnostic": [
            "targetURL": "https://example.com/", "measuredFrom": "server", "resolvedAddresses": [],
            "dns": ["state": "passed", "detail": "synthetic", "milliseconds": -1],
            "tcp": ["state": "notRun", "detail": ""], "tls": ["state": "notRun", "detail": ""], "http": ["state": "notRun", "detail": ""], "totalMilliseconds": 0]]
        let bytes = try JSONSerialization.data(withJSONObject: report)
        #expect(throws: (any Error).self) { try PublicNetworkReply.decode(bytes) }
    }

    private func engine(_ test: String) throws -> Data {
        let payload = try JSONSerialization.data(withJSONObject: ["source": PublicNetworkDiagnostics.source, "test": test])
        return try python("import json,sys,types,io,contextlib\nvalue=json.loads(sys.stdin.read())\nenv={'types':types,'io':io,'contextlib':contextlib}\nexec(compile(value['source'],'fixed-network-program','exec'),env)\nexec(compile(value['test'],'synthetic-network-test','exec'),env)", input: payload)
    }
    private func python(_ script: String, input: Data) throws -> Data {
        let process = Process(), stdin = Pipe(), stdout = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = ["-I", "-c", script]; process.standardInput = stdin; process.standardOutput = stdout
        try process.run()
        try stdin.fileHandleForWriting.write(contentsOf: input); try stdin.fileHandleForWriting.close()
        let result = stdout.fileHandleForReading.readDataToEndOfFile(); process.waitUntilExit()
        #expect(process.terminationStatus == 0)
        return result
    }
}
