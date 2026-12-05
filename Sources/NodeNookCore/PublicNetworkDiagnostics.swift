import Foundation

/// One explicitly authorized HTTP service. No credentials, query tokens, redirects or target lists.
public struct NetworkDiagnosticTarget: Codable, Equatable, Sendable {
    public let url: String
    public init(url: String, authorized: Bool) throws {
        let invalid = NodeNookError.configuration(L10n.text("请确认管理授权，并填写不含账号、查询参数或片段的单个 HTTP/HTTPS 服务地址。"))
        guard authorized, url.utf8.count <= 2048, !url.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.controlCharacters.contains($0) }),
              var parts = URLComponents(string: url), let scheme = parts.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = parts.host, !host.isEmpty, parts.user == nil, parts.password == nil,
              parts.query == nil, parts.fragment == nil, parts.port.map({ (1...65535).contains($0) }) ?? true else { throw invalid }
        parts.scheme = scheme
        guard let canonical = parts.url?.absoluteString else { throw invalid }
        self.url = canonical
    }
}
public struct NetworkInterface: Codable, Sendable { public let name: String; public let state: String; public let addresses: [String] }
public struct NetworkRoute: Codable, Sendable {
    public let family: String
    public let destination: String
    public let gateway: String?
    public let device: String?
    public let preferredSource: String?
    public let isDefault: Bool
}
public struct NetworkListener: Codable, Sendable { public let transport: String; public let localAddress: String; public let process: String? }
public struct WarpReadOnlyStatus: Codable, Sendable {
    public let installation: String
    public let version: String?
    public let serviceState: String
    public let clientState: String
    public let clientOutput: String?
    public let trafficEvidence: String
}
public struct SSHAccessInspection: Codable, Sendable {
    public let currentUser: String
    public let uid: Int
    public let groups: [String]
    public let authorizedKeysState: String
    public let keyFingerprints: [String]
}
public struct ServerNetworkInventory: Codable, Sendable {
    public let capturedAt: String
    public let interfaces: [NetworkInterface]
    public let routes: [NetworkRoute]
    public let listeners: [NetworkListener]
    public let warp: WarpReadOnlyStatus
    public let access: SSHAccessInspection
    public let warnings: [String]
}
public struct DiagnosticStage: Codable, Sendable {
    public let state: String
    public let detail: String
    public let milliseconds: Double?
}
public struct ServiceCertificate: Codable, Sendable {
    public let subject: String
    public let issuer: String
    public let notBefore: String?
    public let notAfter: String?
    public let expiresAt: Double?
    public let daysRemaining: Int?
    public let hostnameVerified: Bool?
}
public struct ServiceDiagnosticResult: Codable, Sendable {
    public let targetURL: String
    public let measuredFrom: String
    public let resolvedAddresses: [String]
    public let connectedAddress: String?
    public let dns: DiagnosticStage
    public let tcp: DiagnosticStage
    public let tls: DiagnosticStage
    public let http: DiagnosticStage
    public let httpStatus: Int?
    public let certificate: ServiceCertificate?
    public let totalMilliseconds: Double
}
public struct PublicNetworkReply: Codable, Sendable {
    public let schema: Int
    public let success: Bool
    public let error: String?
    public let inventory: ServerNetworkInventory?
    public let diagnostic: ServiceDiagnosticResult?
    public static func decode(_ data: Data) throws -> Self {
        guard data.count <= 131072 else { throw NodeNookError.responseTooLarge }
        let reply = try JSONDecoder().decode(Self.self, from: data)
        guard reply.schema == 1, !reply.success || reply.inventory != nil || reply.diagnostic != nil else { throw NodeNookError.invalidResponse }
        if let report = reply.diagnostic {
            guard report.measuredFrom == "server", report.resolvedAddresses.count <= 16,
                  report.totalMilliseconds.isFinite, report.totalMilliseconds >= 0,
                  report.httpStatus.map({ (100...599).contains($0) }) ?? true else { throw NodeNookError.invalidResponse }
            for stage in [report.dns, report.tcp, report.tls, report.http] {
                guard ["passed", "failed", "notRun", "notApplicable", "unknown"].contains(stage.state),
                      stage.milliseconds.map({ $0.isFinite && $0 >= 0 }) ?? true else { throw NodeNookError.invalidResponse }
            }
        }
        return reply
    }
}

/// Fixed, read-only SSH programs. Measurements are from the server, never the Mac.
/// Reuses v1 bounded process execution, route parsing and verified TLS/certificate primitives.
public enum PublicNetworkDiagnostics {
    public static var inventoryCommand: String { command(["operation": "inventory"]) }
    public static func diagnosticCommand(target: NetworkDiagnosticTarget) throws -> String {
        let validated = try NetworkDiagnosticTarget(url: target.url, authorized: true)
        return command(["operation": "diagnostic", "url": validated.url])
    }
    private static func command(_ request: [String: String]) -> String {
        let bytes = try! JSONSerialization.data(withJSONObject: request, options: [.sortedKeys])
        let program = source + "\nmain(json.loads(base64.b64decode('\(bytes.base64EncodedString())')))\n"
        return "python3 -I -c '" + program.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
    public static let source = #"""
# NodeNook network read-only v1
import os,sys,json,subprocess,shutil,socket,ssl,time,datetime,urllib.parse,base64,re,pwd,stat,threading,queue
os.environ['PATH']='/usr/sbin:/usr/bin:/sbin:/bin'
os.environ['LC_ALL']='C'
def run(args,limit=24576,pass_fds=()):
    try:
        # Temporary files avoid unbounded child stdout; the fixed commands have bounded output choices.
        import tempfile
        with tempfile.TemporaryFile() as output:
            result=subprocess.run(args,stdin=subprocess.DEVNULL,stdout=output,stderr=subprocess.DEVNULL,timeout=5,pass_fds=pass_fds)
            output.seek(0);data=output.read(limit+1)
        return result.returncode,data[:limit].decode('utf-8',errors='replace'),len(data)>limit
    except (OSError,subprocess.TimeoutExpired):return None,'',False
def json_command(args,warnings,label):
    status,text,truncated=run(args)
    if status!=0 or truncated:
        warnings.append(label+': unavailable, denied or response too large');return []
    try:
        value=json.loads(text)
        if not isinstance(value,list):raise ValueError()
        return value[:128]
    except Exception:warnings.append(label+': invalid response');return []
def parse_interfaces(rows):
    result=[]
    for row in rows:
        if not isinstance(row,dict) or not isinstance(row.get('ifname'),str):continue
        addresses=[]
        for entry in row.get('addr_info',[])[:32]:
            if isinstance(entry,dict) and entry.get('family') in ['inet','inet6'] and isinstance(entry.get('local'),str):
                addresses.append(entry['local']+'/'+str(entry.get('prefixlen','?')))
        result.append(dict(name=row['ifname'][:100],state=str(row.get('operstate','unknown'))[:40],addresses=addresses))
    return result

def parse_routes(rows,family):
    result=[]
    for row in rows:
        if not isinstance(row,dict):continue
        destination=str(row.get('dst','default'))[:128]
        result.append(dict(family=family,destination=destination,gateway=str(row['gateway'])[:128] if 'gateway' in row else None,
            device=str(row['dev'])[:100] if 'dev' in row else None,preferredSource=str(row.get('prefsrc',row.get('src')))[:128] if row.get('prefsrc',row.get('src')) is not None else None,isDefault=destination in ['default','0.0.0.0/0','::/0']))
    return result

def parse_listeners(text):
    result=[]
    for line in text.splitlines()[:128]:
        row=line.split(None,6)
        if len(row)>=6:
            result.append(dict(transport=row[0][:12],localAddress=row[4][:160],process=row[6][:160] if len(row)>6 else None))
    return result

def warp_state(path=None):
    executable=path if path is not None else shutil.which('warp-cli')
    code,service,_=run(['systemctl','show','warp-svc.service','-p','LoadState','-p','ActiveState','-p','SubState'])
    service=service.strip()[:1024] if code==0 else 'unknown / unavailable or permission denied'
    installation='cliAvailable' if executable else 'unknown'
    version=None;connection='unknown';evidence=None
    if executable:
        code,text,_=run([executable,'--version'],limit=1024)
        if code==0 and text.strip():version=text.strip()[:160]
        code,text,_=run([executable,'status'],limit=2048)
        # Only retain connection state; no enrollment/account/registration identifiers.
        for line in text.splitlines():
            match=re.fullmatch(r'\s*(?:Status update:\s*)?(Connected|Disconnected|Connecting|Disconnecting)\s*',line,re.I)
            if code==0 and match:
                connection=match[1].lower();evidence='Status update: '+match[1];break
        if evidence is None:evidence='status unavailable; no terms accepted or registration attempted'
    else:
        code,text,_=run(['dpkg-query','-W','-f=${Status}','cloudflare-warp'],limit=1024)
        if code==0 and text.strip()=='install ok installed':installation='packageInstalled'
        elif 'LoadState=loaded' in service:installation='serviceObserved'
    return dict(installation=installation,version=version,serviceState=service,clientState=connection,clientOutput=evidence,
        trafficEvidence='unknown; client/service state does not prove routes or traffic are carried by this client')

def fingerprint_lines(text):
    fingerprints=[]
    for line in text.splitlines()[:128]:
        match=re.match(r'^\d+\s+(SHA256:[A-Za-z0-9+/]+)',line)
        if match:fingerprints.append(match[1])
    return fingerprints

def access_state():
    user=pwd.getpwuid(os.geteuid());fingerprints=[];key_state='unknown / default user file not inspected'
    code,groups,_=run(['id','-Gn'],limit=2048)
    groups=groups.split()[:64] if code==0 else []
    path=os.path.join(user.pw_dir,'.ssh','authorized_keys')
    try:
        fd=os.open(path,os.O_RDONLY|os.O_NOFOLLOW|os.O_NONBLOCK)
        try:
            info=os.fstat(fd)
            if not stat.S_ISREG(info.st_mode) or info.st_uid!=user.pw_uid or info.st_size>65536:raise ValueError()
            # Only public key fingerprints leave the host, never key bodies or comments.
            code,text,truncated=run(['ssh-keygen','-lf','/proc/self/fd/'+str(fd)],limit=16384,pass_fds=(fd,))
            if code==0 and not truncated:
                fingerprints=fingerprint_lines(text)
                key_state='observed fingerprints from current user default authorized_keys only; other authorization sources unknown'
            else:key_state='unknown / empty, invalid, denied or unavailable default authorized_keys'
        finally:os.close(fd)
    except FileNotFoundError:key_state='default authorized_keys not observed; effective authorization unknown'
    except (OSError,ValueError):key_state='unknown / unsafe or inaccessible default authorized_keys'
    return dict(currentUser=user.pw_name,uid=user.pw_uid,groups=groups,authorizedKeysState=key_state,keyFingerprints=fingerprints)

def inventory():
    if not sys.platform.startswith('linux'):raise RuntimeError('linux-required')
    warnings=[]
    interfaces=parse_interfaces(json_command(['ip','-json','address','show'],warnings,'interfaces'))
    routes=[]
    for option,family in [('-4','IPv4'),('-6','IPv6')]:
        routes+=parse_routes(json_command(['ip',option,'-json','route','show','table','main'],warnings,family+' routes'),family)
    code,text,truncated=run(['ss','-H','-lntup'])
    listeners=parse_listeners(text) if code==0 else []
    if code!=0 or truncated:warnings.append('listeners unavailable, denied or truncated; process visibility may require privileges')
    elif any(row['process'] is None for row in listeners):warnings.append('some listener owners are unknown without sufficient process visibility')
    return dict(capturedAt=datetime.datetime.now(datetime.timezone.utc).isoformat(),interfaces=interfaces,routes=routes,listeners=listeners,
        warp=warp_state(),access=access_state(),warnings=warnings)

def stage(state='notRun',detail='',milliseconds=None):return dict(state=state,detail=detail,milliseconds=milliseconds)
def milliseconds(start):return round((time.monotonic()-start)*1000,3)
def bounded_dns(host,port):
    answer=queue.Queue(maxsize=1)
    def worker():
        try:answer.put((True,socket.getaddrinfo(host,port,socket.AF_UNSPEC,socket.SOCK_STREAM)))
        except Exception:answer.put((False,None))
    threading.Thread(target=worker,daemon=True).start()
    try:ok,value=answer.get(timeout=5)
    except queue.Empty:raise TimeoutError('dns-timeout')
    if not ok:raise RuntimeError('dns-resolution-failed')
    unique=[]
    for row in value:
        if row[0] not in [socket.AF_INET,socket.AF_INET6]:continue
        if any(item[4][0]==row[4][0] for item in unique):continue
        unique.append(row)
        if len(unique)>=16:break
    if not unique:raise RuntimeError('dns-no-supported-address')
    return unique

def certificate_view(cert):
    def name(parts):return ', '.join(str(k)+'='+str(v) for entry in parts or [] for k,v in entry)[:512]
    expiry=ssl.cert_time_to_seconds(cert['notAfter']) if cert.get('notAfter') else None
    return dict(subject=name(cert.get('subject')),issuer=name(cert.get('issuer')),notBefore=cert.get('notBefore'),notAfter=cert.get('notAfter'),
        expiresAt=expiry,daysRemaining=int((expiry-time.time())//86400) if expiry is not None else None,hostnameVerified=True)

def validate_target(raw):
    if not isinstance(raw,str) or len(raw.encode())>2048 or any(c.isspace() or ord(c)<32 for c in raw):raise ValueError('invalid-service-url')
    parsed=urllib.parse.urlsplit(raw)
    if parsed.scheme not in ['http','https'] or not parsed.hostname or parsed.username is not None or parsed.password is not None or parsed.query or parsed.fragment:raise ValueError('invalid-service-url')
    port=parsed.port if parsed.port is not None else (443 if parsed.scheme=='https' else 80)
    if not 1<=port<=65535:raise ValueError('invalid-service-port')
    return parsed,port

def diagnostic(raw):
    parsed,port=validate_target(raw);started=time.monotonic()
    report=dict(targetURL=raw,measuredFrom='server',resolvedAddresses=[],connectedAddress=None,dns=stage(),tcp=stage(),tls=stage(),http=stage(),httpStatus=None,certificate=None,totalMilliseconds=0)
    connection=None;section='dns';phase=time.monotonic()
    try:
        records=bounded_dns(parsed.hostname,port)
        report['resolvedAddresses']=[item[4][0] for item in records]
        report['dns']=stage('passed','server resolver returned addresses',milliseconds(phase))
        # One resolved address, one service. No subnet or port-range scanning.
        record=next((item for item in records if item[0]==socket.AF_INET),records[0])
        section='tcp';phase=time.monotonic()
        connection=socket.socket(record[0],socket.SOCK_STREAM);connection.settimeout(5);connection.connect(record[4])
        report['connectedAddress']=record[4][0]
        report['tcp']=stage('passed','TCP connect to selected resolved address; not ICMP or SSH latency',milliseconds(phase))
        if parsed.scheme=='https':
            section='tls';phase=time.monotonic()
            context=ssl.create_default_context()
            connection=context.wrap_socket(connection,server_hostname=parsed.hostname)
            report['certificate']=certificate_view(connection.getpeercert())
            report['tls']=stage('passed','system trust chain and requested hostname verified',milliseconds(phase))
        else:report['tls']=stage('notApplicable','HTTP service; no TLS requested')
        section='http';phase=time.monotonic()
        authority=('['+parsed.hostname+']') if ':' in parsed.hostname else parsed.hostname
        if port!=(443 if parsed.scheme=='https' else 80):authority+=':'+str(port)
        path=parsed.path or '/'
        request=('HEAD '+path+' HTTP/1.1\r\nHost: '+authority+'\r\nUser-Agent: NodeNook/2.0\r\nConnection: close\r\n\r\n').encode('ascii')
        connection.sendall(request);response=b'';deadline=time.monotonic()+5
        while b'\r\n\r\n' not in response and len(response)<16384:
            remaining=deadline-time.monotonic()
            if remaining<=0:raise TimeoutError('http-timeout')
            connection.settimeout(remaining)
            part=connection.recv(min(4096,16384-len(response)))
            if not part:break
            response+=part
        if b'\r\n\r\n' not in response:raise RuntimeError('incomplete-http-response')
        first=response.split(b'\r\n',1)[0]
        match=re.fullmatch(rb'HTTP/1\.[01] ([1-5][0-9]{2})(?: .*)?',first)
        if not match:raise RuntimeError('invalid-http-status')
        report['httpStatus']=int(match[1]);report['http']=stage('passed','HEAD response received; no body, redirect or credentials followed',milliseconds(phase))
    except ssl.SSLCertVerificationError:
        report['tls']=stage('failed','certificate trust, validity or hostname verification failed; no insecure fallback',milliseconds(phase))
    except (socket.timeout,TimeoutError):report[section]=stage('failed',section+' operation timed out',milliseconds(phase))
    except socket.gaierror:report['dns']=stage('failed','server DNS resolution failed',milliseconds(phase))
    except (OSError,RuntimeError,ValueError,UnicodeError):report[section]=stage('failed',section+' operation failed or response invalid',milliseconds(phase))
    finally:
        if connection is not None:
            try:connection.close()
            except OSError:pass
        report['totalMilliseconds']=milliseconds(started)
    return report

def main(request):
    try:
        if request.get('operation')=='inventory':reply=dict(schema=1,success=True,inventory=inventory())
        elif request.get('operation')=='diagnostic':reply=dict(schema=1,success=True,diagnostic=diagnostic(request.get('url')))
        else:raise ValueError('invalid-operation')
        encoded=json.dumps(reply)
        if len(encoded.encode())>131072:raise RuntimeError('response-too-large')
        print(encoded)
    except Exception as error:
        print(json.dumps(dict(schema=1,success=False,error='network inspection unavailable: '+type(error).__name__)))
"""#
}
