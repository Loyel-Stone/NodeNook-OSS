import Foundation

public enum WorkspaceReadState: String, Codable, Sendable {
    case available, permissionDenied, unavailable, unknown
}

public struct WorkspaceDockerSnapshot: Codable, Sendable {
    public struct Container: Codable, Identifiable, Sendable {
        public let id: String
        public let name: String
        public let state: String
        public let portainer: Bool
        public var cpu: String?
        public var memory: String?
    }

    public let access: WorkspaceReadState
    public let resourceAccess: WorkspaceReadState?
    public let containers: [Container]
    public let truncated: Bool
}

public struct WorkspaceCertbotSnapshot: Codable, Sendable {
    public struct Certificate: Codable, Identifiable, Sendable {
        public let name: String
        public let expires: String
        public var id: String { name }
    }

    public struct RenewalTimer: Codable, Identifiable, Sendable {
        public let id: String
        public let active: String?
        public let installation: String?
        public let next: String?
    }

    public let access: WorkspaceReadState
    public let certificates: [Certificate]
    public let timerAccess: WorkspaceReadState
    public let timers: [RenewalTimer]
    public let truncated: Bool
}

extension WorkspaceApplication {
    static let specializedReaders = #"""
def application_probe(args,env=None):
    try:
        reply=subprocess.run(args,stdin=subprocess.DEVNULL,stdout=subprocess.PIPE,stderr=subprocess.PIPE,timeout=6,env=env)
    except PermissionError:return 'permissionDenied',''
    except (OSError,subprocess.SubprocessError):return 'unavailable',''
    if reply.returncode:
        error=reply.stderr[:4096].decode(errors='replace').lower()
        if any(word in error for word in ['permission denied','access denied','operation not permitted']):
            return 'permissionDenied',''
        return 'unavailable',''
    if len(reply.stdout)>32768:return 'unknown',''
    return 'available',reply.stdout.decode(errors='replace')

def docker_snapshot():
    result=dict(access='unavailable',resourceAccess=None,containers=[],truncated=False)
    executable=shutil.which('docker')
    if not executable:return result
    # Explicit local socket. Ignore any configured remote Docker context or daemon.
    env={key:value for key,value in os.environ.items() if not key.startswith('DOCKER_')}
    env['LC_ALL']='C'
    docker=[executable,'--host','unix:///var/run/docker.sock']
    names='{"id":{{json .ID}},"name":{{json .Names}},"state":{{json .State}},"image":{{json .Image}}}'
    access,output=application_probe(docker+['ps','--all','--last','41','--format',names],env)
    result['access']=access
    if access!='available':return result
    try:
        for line in output.splitlines()[:41]:
            row=json.loads(line)
            ident,name,state,image=(row.get(k) for k in ['id','name','state','image'])
            if not all(isinstance(value,str) for value in [ident,name,state,image]):raise ValueError('docker fields')
            if not re.fullmatch(r'[0-9a-f]{12,64}',ident) or not re.fullmatch(r'[A-Za-z0-9][A-Za-z0-9_.-]{0,127}',name):
                raise ValueError('docker identity')
            state=state if state in ['created','running','paused','restarting','removing','exited','dead'] else 'unknown'
            portainer=bool(re.fullmatch(r'(?:(?:docker\.io|index\.docker\.io)/)?portainer/portainer(?:-ce|-ee)?(?::[A-Za-z0-9_.-]+|@sha256:[0-9a-f]{64})?',image))
            result['containers'].append(dict(id=ident,name=name,state=state,portainer=portainer))
    except (ValueError,AttributeError):
        result.update(access='unknown',containers=[])
        return result
    result['truncated']=len(result['containers'])>40
    result['containers']=result['containers'][:40]
    active={row['id']:row for row in result['containers'] if row['state']=='running'}
    if not active:return result
    format='{"id":{{json .ID}},"cpu":{{json .CPUPerc}},"memory":{{json .MemUsage}}}'
    access,output=application_probe(docker+['stats','--no-stream','--format',format,*active],env)
    result['resourceAccess']=access
    if access!='available':return result
    try:
        for line in output.splitlines()[:40]:
            row=json.loads(line)
            ident=row.get('id')
            if not isinstance(ident,str) or ident not in active:continue
            for key in ['cpu','memory']:
                value=row.get(key)
                if isinstance(value,str) and re.fullmatch(r'[0-9A-Za-z.% /]{1,50}',value):
                    active[ident][key]=value
    except (ValueError,AttributeError):
        result['resourceAccess']='unknown'
    return result

def certbot_snapshot(root='/etc/letsencrypt'):
    base=pathlib.Path(root)
    result=dict(access='available',certificates=[],timers=[],truncated=False)
    timers=['certbot.timer','certbot-renew.timer','snap.certbot.renew.timer']
    access,text=application_probe(['systemctl','show',*timers,'-p','Id','-p','LoadState',
        '-p','ActiveState','-p','UnitFileState','-p','NextElapseUSecRealtime','--no-pager'])
    result['timerAccess']=access
    if access=='available':
        for block in text.split('\n\n'):
            values=dict(line.split('=',1) for line in block.splitlines() if '=' in line)
            if values.get('Id') in timers and values.get('LoadState')=='loaded':
                result['timers'].append(dict(id=values['Id'],active=values.get('ActiveState'),
                    installation=values.get('UnitFileState'),next=(values.get('NextElapseUSecRealtime') or '')[:100]))
    openssl=shutil.which('openssl')
    if not openssl:
        result['access']='unavailable'
        return result
    try:
        import itertools
        with os.scandir(base/'live') as items:
            entries=list(itertools.islice(items,41))
    except PermissionError:
        result['access']='permissionDenied'
        return result
    except OSError:
        result['access']='unknown'
        return result
    result['truncated']=len(entries)>40
    for entry in entries[:40]:
        name=entry.name
        if not re.fullmatch(r'[A-Za-z0-9][A-Za-z0-9_.-]{0,127}',name):continue
        try:
            if not entry.is_dir(follow_symlinks=False):continue
            public_cert=(pathlib.Path(entry.path)/'cert.pem').resolve(strict=True)
            expected=base/'archive'/name
            if public_cert.parent!=expected or not re.fullmatch(r'cert[0-9]+\.pem',public_cert.name):
                if result['access']!='permissionDenied':result['access']='unknown'
                continue
        except PermissionError:
            result['access']='permissionDenied'
            continue
        except (OSError,RuntimeError):
            if result['access']!='permissionDenied':result['access']='unknown'
            continue
        access,text=application_probe([openssl,'x509','-in',str(public_cert),'-noout','-enddate'])
        if access=='available' and re.fullmatch(r'notAfter=[A-Za-z0-9 :+.-]{1,80}\s*',text):
            result['certificates'].append(dict(name=name,expires=text.strip().split('=',1)[1]))
        elif access=='permissionDenied':
            result['access']='permissionDenied'
        elif result['access']!='permissionDenied':
            result['access']='unknown'
    return result

def read_application_details(unit,state):
    if 'LoadState=loaded' not in (state.get('serviceStatus') or '').splitlines():return
    if unit=='docker.service':state['docker']=docker_snapshot()
    if unit in ['certbot.service','certbot-renew.service','snap.certbot.renew.service']:
        state['certbot']=certbot_snapshot()
"""#
}
