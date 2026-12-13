import os,sys,json,pathlib,subprocess,time,re,shutil,base64,stat,tempfile,hashlib,fcntl
os.environ['PATH']='/usr/sbin:/usr/bin:/sbin:/bin'
os.environ['LC_ALL']='C'
SSH_SESSION=sys.argv[1] if len(sys.argv)>1 else os.environ.get('SSH_CONNECTION','')
def command(args):
    return subprocess.run(args,stdout=subprocess.PIPE,stderr=subprocess.DEVNULL,timeout=900 if args and args[0]=='apt-get' else 30)
def run(args):
    result=command(args)
    if result.returncode:raise RuntimeError('fixed-command-failed')
    return result.stdout.decode(errors='replace').strip()
def optional(args):
    try:
        result=command(args)
        return result.stdout.decode(errors='replace').strip() if result.returncode==0 else 'unknown / permission denied or unavailable'
    except (OSError,subprocess.TimeoutExpired):return 'unknown / permission denied or unavailable'
def read_queue():
    routes=json.loads(run(['ip','-json','route','show','default']))
    names=sorted({r['dev'] for r in routes if isinstance(r.get('dev'),str)})
    if len(names)!=1 or re.fullmatch(r'[a-zA-Z0-9_.-]{1,15}',names[0]) is None:
        raise RuntimeError('ambiguous-default-interface')
    iface=names[0]
    rows=json.loads(run(['tc','-json','-details','qdisc','show','dev',iface]))
    roots=[r for r in rows if r.get('root') is True]
    if len(roots)!=1:raise RuntimeError('existing-interface-queue-not-supported')
    return iface,roots[0],[r for r in rows if r.get('root') is not True]
def mq_leaves(root,children):
    if root.get('kind')!='mq' or not children:return False
    major=root.get('handle','').split(':',1)[0].lstrip('0')
    parents=[r.get('parent','') for r in children]
    return (len(set(parents))==len(parents) and
            set(parents)=={major+':'+format(i,'x') for i in range(1,len(children)+1)})
def queue_is_fq(root,children):
    return root.get('kind')=='fq' or (mq_leaves(root,children) and all(r.get('kind')=='fq' for r in children))
def stock_queue(q,iface):
    if q.get('handle')!='0:' or q.get('offload') or any(k in q for k in ('ingress_block','egress_block','stab')):
        return False
    kind=q.get('kind');opts=q.get('options',{})
    if kind in ['noqueue','mq']:return opts=={}
    if kind=='pfifo_fast':
        default=dict(bands=3,priomap=[1,2,2,2,1,2,0,0,1,1,1,1,1,1,1,1])
        return opts in [{},default,dict(default,multiqueue=False)]
    if kind!='fq_codel':return False
    links=json.loads(run(['ip','-json','link','show','dev',iface]))
    if len(links)!=1 or links[0].get('link_type')!='ether' or type(links[0].get('mtu')) is not int:return False
    defaults=dict(limit=10240,flows=1024,quantum=links[0]['mtu']+14,memory_limit=33554432,ecn=True,drop_batch=64)
    if not isinstance(opts,dict):return False
    return (set(opts)==set(defaults)|{'target','interval'} and
            all(opts[k]==v for k,v in defaults.items()) and
            opts['target'] in (4999,5000) and opts['interval'] in (99999,100000))
def queue_change():
    iface,root,children=read_queue()
    if queue_is_fq(root,children):return None
    if root.get('kind') not in ['pfifo_fast','noqueue','fq_codel','mq']:
        raise RuntimeError('existing-interface-queue-not-supported')
    if any(r.get('kind') in ['ingress','clsact'] for r in children):
        raise RuntimeError('existing-interface-filter')
    if not stock_queue(root,iface):raise RuntimeError('existing-interface-queue-not-default')
    parents=[]
    if root['kind']=='mq':
        if not mq_leaves(root,children) or not all(stock_queue(r,iface) for r in children):
            raise RuntimeError('existing-interface-queue-not-default')
        parents=[r['parent'] for r in children if r.get('kind')=='fq_codel']
    elif children:raise RuntimeError('existing-interface-queue-not-default')
    if json.loads(run(['tc','-json','filter','show','dev',iface,'root'])):
        raise RuntimeError('existing-interface-filter')
    for parent in parents:
        if json.loads(run(['tc','-json','filter','show','dev',iface,'parent',parent])):
            raise RuntimeError('existing-interface-filter')
    # Keep the multiqueue root type. A distinct handle ensures Linux reattaches
    # its default leaves from the newly selected fq sysctl in a single operation.
    return ['tc','qdisc','replace','dev',iface,'root']+(['handle','7e00:','mq'] if root['kind']=='mq' else ['fq'])
def inspect():
    if not sys.platform.startswith('linux'):raise RuntimeError('linux-required')
    release={}
    for line in pathlib.Path('/etc/os-release').read_text().splitlines():
        if '=' in line:
            k,v=line.split('=',1);release[k]=v.strip('"')
    memory=dict((a.rstrip(':'),int(b)*1024) for a,b,*rest in (x.split() for x in pathlib.Path('/proc/meminfo').read_text().splitlines()))
    cpu=next((line.split(':',1)[1].strip() for line in pathlib.Path('/proc/cpuinfo').read_text().splitlines() if line.startswith(('model name','Hardware'))),'unknown')
    disk=shutil.disk_usage('/')
    swaps=[]
    for line in pathlib.Path('/proc/swaps').read_text().splitlines()[1:]:
        row=line.split()
        if len(row)!=5 or not row[2].isdigit():raise ValueError('invalid-swap-state')
        swaps.append(int(row[2])*1024)
    queue='unknown / unavailable';queue_ready=False;queue_details=None
    try:
        iface,root,children=read_queue()
        queue=root.get('kind','unknown')
        queue_ready=queue_is_fq(root,children)
        queue_details=json.dumps(dict(device=iface,root=root,children=children))[:4096]
    except Exception:pass
    sync=optional(['timedatectl','show','-p','NTPSynchronized','--value'])
    firewall=optional(['ufw','status'])
    if firewall.startswith('unknown'):firewall=optional(['nft','list','ruleset']) or 'unknown / empty ruleset'
    dependencies=[x for x in ['python3','sysctl','ip','tc','timedatectl','systemctl'] if shutil.which(x) is None]
    return dict(os=release.get('PRETTY_NAME',release.get('ID','unknown')),cpu=cpu,cpuCount=os.cpu_count() or 1,
        memoryTotalBytes=memory.get('MemTotal',0),memoryAvailableBytes=memory.get('MemAvailable',0),
        diskTotalBytes=disk.total,diskAvailableBytes=disk.free,
        uptimeSeconds=float(pathlib.Path('/proc/uptime').read_text().split()[0]),load=' '.join(pathlib.Path('/proc/loadavg').read_text().split()[:3]),
        congestion=optional(['sysctl','-n','net.ipv4.tcp_congestion_control']),defaultQueue=optional(['sysctl','-n','net.core.default_qdisc']),
        interfaceQueue=queue,bbrQueueReady=queue_ready,bbrQueueDetails=queue_details,swapBytes=sum(swaps),timezone=optional(['timedatectl','show','-p','Timezone','--value']),
        ntpSynchronized=True if sync=='yes' else False if sync=='no' else None,
        fail2ban=optional(['systemctl','show','fail2ban.service','-p','LoadState','-p','ActiveState']),firewall=firewall[:8192],
        environment='missing tools: '+', '.join(dependencies) if dependencies else 'Linux inspection tools available')
def apply(action):
    if action=='enableBBR':
        apply_bbr_queue()
    elif action=='setTimezoneUTC':run(['timedatectl','set-timezone','UTC'])
    elif action=='enableTimeSync':
        if command(['systemctl','is-active','--quiet','chrony']).returncode==0:raise RuntimeError('other-time-daemon')
        if run(['systemctl','show','systemd-timesyncd.service','-p','LoadState','--value'])!='loaded':raise RuntimeError('timesyncd-not-installed')
        run(['timedatectl','set-ntp','true'])
    elif action=='startFail2ban':
        if run(['systemctl','show','fail2ban.service','-p','LoadState','--value'])!='loaded':raise RuntimeError('fail2ban-not-installed')
        run(['fail2ban-client','-t'])
        run(['systemctl','start','fail2ban.service'])
    else:raise ValueError('unsupported-operation')
def verify(action,state):
    if action=='enableBBR':return state['congestion']=='bbr' and state['defaultQueue']=='fq' and state.get('bbrQueueReady',state['interfaceQueue']=='fq')
    if action=='setTimezoneUTC':return state['timezone'] in ['UTC','Etc/UTC']
    if action=='enableTimeSync':return run(['timedatectl','show','-p','NTP','--value'])=='yes'
    if action=='startFail2ban':return 'ActiveState=active' in state['fail2ban']
    return False
def main(request):
    mutation=False;state=None
    try:
        state=inspect()
        if request is not None:
            if os.geteuid()!=0:raise PermissionError('root-or-passwordless-sudo-required')
            if request.get('action') not in ['enableBBR','setTimezoneUTC','enableTimeSync','startFail2ban'] or not time.time()<request.get('expiresAt',0)<=time.time()+300:raise PermissionError('authorization-expired')
            # Any failure after this point may include a partial effect; never auto-retry.
            mutation=True;apply(request['action']);state=inspect()
            if not verify(request['action'],state):raise RuntimeError('write-readback-failed')
        print(json.dumps(dict(schema=1,success=True,outcome='confirmed' if mutation else 'read',snapshot=state)))
    except Exception as e:
        if mutation:
            try:state=inspect()
            except Exception:state=None
        print(json.dumps(dict(schema=1,success=False,outcome='unknown' if mutation else 'rejected',error=str(e)[:160],snapshot=state)))
# System ownership, bounded sysctl and queue checks, and swap-unit persistence.
NETWORK_FILE='/etc/sysctl.d/90-nodenook-public-network.conf'
NETWORK_TEXT='# NodeNook Public owned networking settings\nnet.ipv4.tcp_congestion_control = bbr\nnet.core.default_qdisc = fq\n'
SWAP='/var/lib/nodenook-public/swapfile'
SWAP_UNIT='var-lib-nodenook\\x2dpublic-swapfile.swap'
SWAP_UNIT_FILE='/etc/systemd/system/'+SWAP_UNIT
SWAP_TEXT='[Unit]\nDescription=NodeNook Public owned swap\n[Swap]\nWhat='+SWAP+'\n[Install]\nWantedBy=swap.target\n'
JAIL='/etc/fail2ban/jail.d/90-nodenook-public-sshd.local'
FQ_HELPER='/usr/local/lib/nodenook-public-fq.py'
FQ_UNIT_FILE='/etc/systemd/system/nodenook-public-fq.service'
MODULES_FILE='/etc/modules-load.d/nodenook-public-network.conf'
MODULES_TEXT='# NodeNook Public owned modules\ntcp_bbr\nsch_fq\n'
FQ_BOOT_PREVIOUS_SHA='4b2076f4c5c1379c8d169ac99ddabd690e70a448f5a36c7bb83434176dcd138d'
FQ_BOOT='''import os,json,re,subprocess
os.environ['PATH']='/usr/sbin:/usr/bin:/sbin:/bin'
def run(args):
 p=subprocess.run(args,stdout=subprocess.PIPE,stderr=subprocess.DEVNULL,timeout=20)
 if p.returncode:raise RuntimeError('queue-command-failed')
 return p.stdout.decode()
''' + r'''
def read_queue():
    routes=json.loads(run(['ip','-json','route','show','default']))
    names=sorted({r['dev'] for r in routes if isinstance(r.get('dev'),str)})
    if len(names)!=1 or re.fullmatch(r'[a-zA-Z0-9_.-]{1,15}',names[0]) is None:
        raise RuntimeError('ambiguous-default-interface')
    iface=names[0]
    rows=json.loads(run(['tc','-json','-details','qdisc','show','dev',iface]))
    roots=[r for r in rows if r.get('root') is True]
    if len(roots)!=1:raise RuntimeError('existing-interface-queue-not-supported')
    return iface,roots[0],[r for r in rows if r.get('root') is not True]
def mq_leaves(root,children):
    if root.get('kind')!='mq' or not children:return False
    major=root.get('handle','').split(':',1)[0].lstrip('0')
    parents=[r.get('parent','') for r in children]
    return (len(set(parents))==len(parents) and
            set(parents)=={major+':'+format(i,'x') for i in range(1,len(children)+1)})
def queue_is_fq(root,children):
    return root.get('kind')=='fq' or (mq_leaves(root,children) and all(r.get('kind')=='fq' for r in children))
def stock_queue(q,iface):
    if q.get('handle')!='0:' or q.get('offload') or any(k in q for k in ('ingress_block','egress_block','stab')):
        return False
    kind=q.get('kind');opts=q.get('options',{})
    if kind in ['noqueue','mq']:return opts=={}
    if kind=='pfifo_fast':
        default=dict(bands=3,priomap=[1,2,2,2,1,2,0,0,1,1,1,1,1,1,1,1])
        return opts in [{},default,dict(default,multiqueue=False)]
    if kind!='fq_codel':return False
    links=json.loads(run(['ip','-json','link','show','dev',iface]))
    if len(links)!=1 or links[0].get('link_type')!='ether' or type(links[0].get('mtu')) is not int:return False
    defaults=dict(limit=10240,flows=1024,quantum=links[0]['mtu']+14,memory_limit=33554432,ecn=True,drop_batch=64)
    if not isinstance(opts,dict):return False
    return (set(opts)==set(defaults)|{'target','interval'} and
            all(opts[k]==v for k,v in defaults.items()) and
            opts['target'] in (4999,5000) and opts['interval'] in (99999,100000))
def queue_change():
    iface,root,children=read_queue()
    if queue_is_fq(root,children):return None
    if root.get('kind') not in ['pfifo_fast','noqueue','fq_codel','mq']:
        raise RuntimeError('existing-interface-queue-not-supported')
    if any(r.get('kind') in ['ingress','clsact'] for r in children):
        raise RuntimeError('existing-interface-filter')
    if not stock_queue(root,iface):raise RuntimeError('existing-interface-queue-not-default')
    parents=[]
    if root['kind']=='mq':
        if not mq_leaves(root,children) or not all(stock_queue(r,iface) for r in children):
            raise RuntimeError('existing-interface-queue-not-default')
        parents=[r['parent'] for r in children if r.get('kind')=='fq_codel']
    elif children:raise RuntimeError('existing-interface-queue-not-default')
    if json.loads(run(['tc','-json','filter','show','dev',iface,'root'])):
        raise RuntimeError('existing-interface-filter')
    for parent in parents:
        if json.loads(run(['tc','-json','filter','show','dev',iface,'parent',parent])):
            raise RuntimeError('existing-interface-filter')
    # Keep the multiqueue root type. A distinct handle ensures Linux reattaches
    # its default leaves from the newly selected fq sysctl in a single operation.
    return ['tc','qdisc','replace','dev',iface,'root']+(['handle','7e00:','mq'] if root['kind']=='mq' else ['fq'])
if run(['sysctl','-n','net.core.default_qdisc']).strip()!='fq':
 raise RuntimeError('fq-default-not-active')
change=queue_change()
if change:run(change)
_,root,children=read_queue()
if not queue_is_fq(root,children):raise RuntimeError('queue-readback-failed')
'''
FQ_UNIT_TEXT='[Unit]\nDescription=NodeNook Public guarded fq queue\nWants=network-online.target\nAfter=network-online.target systemd-sysctl.service\n[Service]\nType=oneshot\nExecStart=/usr/bin/python3 -I '+FQ_HELPER+'\nRemainAfterExit=yes\n[Install]\nWantedBy=multi-user.target\n'
PROTECTED_UNITS=re.compile(r'^(ssh|sshd|systemd.*|network.*|NetworkManager.*|dbus.*|ufw|firewalld|nftables|iptables|ip6tables|fail2ban|x-ui|warp-svc|polkit|cron|crond|auditd|rsyslog|journald|tailscale.*|openvpn.*|wg-quick.*)([.@-].*)?\.service$',re.I)
def safe_file(path,limit=131072):
    p=pathlib.Path(path)
    if not p.exists() and not p.is_symlink():return None
    st=p.lstat()
    if not stat.S_ISREG(st.st_mode) or st.st_uid!=0 or st.st_mode&0o022 or st.st_size>limit or p.resolve()!=p:raise RuntimeError('unsafe-existing-file')
    return p.read_text()
def safe_parent(path):
    p=pathlib.Path(path)
    for directory in reversed([p.parent,*p.parent.parents]):
        st=directory.lstat()
        if not stat.S_ISDIR(st.st_mode) or st.st_uid!=0 or st.st_mode&0o022 or directory.resolve()!=directory:raise RuntimeError('unsafe-parent-directory')
def write_owned(path,text,allowed=None,mode=0o644):
    safe_parent(path)
    previous=safe_file(path)
    if previous is not None and previous not in ([text] if allowed is None else allowed):raise RuntimeError('unknown-owned-configuration')
    if previous==text:return
    p=pathlib.Path(path);fd,name=tempfile.mkstemp(prefix='.nodenook-public-',dir=str(p.parent))
    try:
        os.fchmod(fd,mode)
        with os.fdopen(fd,'w') as stream:stream.write(text);stream.flush();os.fsync(stream.fileno())
        os.replace(name,path)
    finally:
        if os.path.exists(name):os.unlink(name)
def system_release():
    values={}
    for line in pathlib.Path('/etc/os-release').read_text().splitlines():
        if '=' in line:
            k,v=line.split('=',1);values[k]=v.strip('"')
    return values
def require_apt():
    if system_release().get('ID') not in ['ubuntu','debian'] or shutil.which('apt-get') is None:raise RuntimeError('supported-apt-system-required')
def validate_options(options):
    allowed={'persistentBBR','swapMiB','timezone','enableNTP','installFail2ban','allowSSHFirewall','sshPort','serviceUnit'}
    if not isinstance(options,dict) or set(options)-allowed:raise ValueError('invalid-options')
    o=dict(persistentBBR=False,swapMiB=0,timezone='',enableNTP=True,installFail2ban=False,allowSSHFirewall=False,sshPort=22,serviceUnit='');o.update(options)
    if any(type(o[k]) is not bool for k in ['persistentBBR','enableNTP','installFail2ban','allowSSHFirewall']):raise ValueError('invalid-options')
    if type(o['swapMiB']) is not int or o['swapMiB'] not in [0,512,1024,2048,4096] or type(o['sshPort']) is not int or not 1<=o['sshPort']<=65535:raise ValueError('invalid-options')
    if not isinstance(o['timezone'],str) or (o['timezone'] and (len(o['timezone'])>80 or re.fullmatch(r'[A-Za-z0-9_+-]+(/[A-Za-z0-9_+-]+)*',o['timezone']) is None)):raise ValueError('invalid-timezone')
    if not isinstance(o['serviceUnit'],str) or (o['serviceUnit'] and (len(o['serviceUnit'])>100 or re.fullmatch(r'[A-Za-z0-9][A-Za-z0-9_.@-]*\.service',o['serviceUnit']) is None)):raise ValueError('invalid-service')
    return o
def require_current_ssh(port):
    fields=SSH_SESSION.split()
    if len(fields)!=4 or not fields[3].isdigit() or not 1<=int(fields[3])<=65535:raise RuntimeError('ssh-session-port-unverified')
    if re.fullmatch(r'[0-9a-fA-F:.]+',fields[0]) is None:raise RuntimeError('ssh-session-client-unverified')
    return fields[0],int(fields[3])
def unit_loaded(unit):
    return run(['systemctl','show',unit,'-p','LoadState','--value'])=='loaded'
def require_service(unit):
    if not unit or re.fullmatch(r'[A-Za-z0-9][A-Za-z0-9_.@-]*\.service',unit) is None or PROTECTED_UNITS.fullmatch(unit):raise RuntimeError('protected-or-invalid-service')
    if not unit_loaded(unit):raise RuntimeError('service-not-loaded')
    aliases=run(['systemctl','show',unit,'-p','Id','-p','Names','--value']).split()
    if not aliases or any(PROTECTED_UNITS.fullmatch(x) for x in aliases):raise RuntimeError('protected-service-alias')
    executable=run(['systemctl','show',unit,'-p','ExecStart','--value']).lower()
    if re.search(r'(sshd|networkmanager|/ip |/nft|/iptables|/ufw|/firewalld|tailscaled|openvpn)',executable):raise RuntimeError('protected-service-executable')
def sysctl_conflicts():
    desired={'net.ipv4.tcp_congestion_control':'bbr','net.core.default_qdisc':'fq'}
    paths=[pathlib.Path('/etc/sysctl.conf')]
    for directory in ['/etc/sysctl.d','/run/sysctl.d','/usr/lib/sysctl.d']:
        paths+=sorted(pathlib.Path(directory).glob('*.conf'))
    for p in paths:
        if str(p)==NETWORK_FILE or not p.exists():continue
        # Ubuntu's conventional alias is read from its canonical file only.
        if str(p)=='/etc/sysctl.d/99-sysctl.conf' and p.resolve()==pathlib.Path('/etc/sysctl.conf'):continue
        text=safe_file(str(p)) or ''
        for line in text.splitlines():
            line=line.split('#',1)[0].split(';',1)[0].strip().lstrip('-')
            pair=re.split(r'\s*=\s*|\s+',line,maxsplit=1)
            if len(pair)==2 and pair[0].replace('/','.') in desired and pair[1].strip()!=desired[pair[0].replace('/','.')]:
                # v1's exception: accept only an unmodified distro procps default.
                vendor=False
                if str(p)=='/etc/sysctl.d/10-bufferbloat.conf' and pair[0].replace('/','.')=='net.core.default_qdisc' and pair[1].strip()=='fq_codel':
                    rows=[r.split() for r in optional(['dpkg-query','-W','-f=${Conffiles}','procps']).splitlines()]
                    matches=[r for r in rows if r and r[0]==str(p)]
                    vendor=len(matches)==1 and len(matches[0])==2 and hashlib.md5(p.read_bytes(),usedforsecurity=False).hexdigest()==matches[0][1]
                if not vendor:raise RuntimeError('administrator-sysctl-conflict')
def previous_fq_helper(text):
    return text is not None and hashlib.sha256(text.encode()).hexdigest()==FQ_BOOT_PREVIOUS_SHA
def bbr_modules(probe):
    available=run(['sysctl','-n','net.ipv4.tcp_available_congestion_control']).split()
    modules=[]
    if 'bbr' not in available:modules.append(('tcp_bbr','bbr-unavailable'))
    if run(['sysctl','-n','net.core.default_qdisc'])!='fq':modules.append(('sch_fq','fq-unavailable'))
    for module,error in modules:
        args=['modprobe','-q']+(['-n'] if probe else [])+[module]
        try:result=command(args)
        except (OSError,subprocess.TimeoutExpired):raise RuntimeError(error)
        if result.returncode:raise RuntimeError(error)
    if not probe and 'bbr' not in run(['sysctl','-n','net.ipv4.tcp_available_congestion_control']).split():
        raise RuntimeError('bbr-unavailable')
def bbr_preflight():
    if safe_file(NETWORK_FILE) not in [None,NETWORK_TEXT]:raise RuntimeError('unknown-network-configuration')
    safe_parent(NETWORK_FILE);sysctl_conflicts()
    for path,text in [(FQ_HELPER,FQ_BOOT),(FQ_UNIT_FILE,FQ_UNIT_TEXT),(MODULES_FILE,MODULES_TEXT)]:
        safe_parent(path)
        existing=safe_file(path)
        if existing not in [None,text] and not (path==FQ_HELPER and previous_fq_helper(existing)):
            raise RuntimeError('unknown-network-configuration')
    queue_change()
    bbr_modules(probe=True)
def apply_bbr_queue():
    change=queue_change()
    bbr_modules(probe=False)
    if run(['sysctl','-n','net.core.default_qdisc'])!='fq':
        run(['sysctl','-w','net.core.default_qdisc=fq'])
    if change:run(change)
    if run(['sysctl','-n','net.ipv4.tcp_congestion_control'])!='bbr':
        run(['sysctl','-w','net.ipv4.tcp_congestion_control=bbr'])
def persist_bbr():
    bbr_preflight();apply('enableBBR');write_owned(NETWORK_FILE,NETWORK_TEXT)
    previous=safe_file(FQ_HELPER)
    write_owned(FQ_HELPER,FQ_BOOT,allowed=[FQ_BOOT,previous] if previous_fq_helper(previous) else None)
    for path,text in [(FQ_UNIT_FILE,FQ_UNIT_TEXT),(MODULES_FILE,MODULES_TEXT)]:write_owned(path,text)
    run(['systemctl','daemon-reload']);run(['systemctl','enable','--now','nodenook-public-fq.service'])
def swap_preflight(mib):
    active=pathlib.Path('/proc/swaps').read_text().splitlines()[1:]
    if active:return 'preserve-existing-swap'
    planned=[r for r in (safe_file('/etc/fstab') or '').splitlines() if r.strip() and not r.lstrip().startswith('#') and len(r.split())>=3 and r.split()[2]=='swap']
    if planned:raise RuntimeError('existing-inactive-swap-configuration')
    if not mib:raise RuntimeError('swap-size-required')
    root=pathlib.Path(SWAP).parent
    if root.exists() or root.is_symlink() or pathlib.Path(SWAP_UNIT_FILE).exists() or pathlib.Path(SWAP_UNIT_FILE).is_symlink():raise RuntimeError('unknown-swap-configuration')
    safe_parent(str(root));safe_parent(SWAP_UNIT_FILE)
    if run(['findmnt','-n','-o','FSTYPE','--target','/var/lib']) not in ['ext4','xfs']:raise RuntimeError('unsupported-swap-filesystem')
    if shutil.disk_usage('/var/lib').free<mib*1048576+2147483648:raise RuntimeError('insufficient-swap-disk')
    return 'create'
def create_swap(mib):
    if swap_preflight(mib)!='create':return
    root=pathlib.Path(SWAP).parent;root.mkdir(mode=0o700)
    fd=os.open(SWAP,os.O_CREAT|os.O_EXCL|os.O_NOFOLLOW|os.O_RDWR,0o600)
    try:os.posix_fallocate(fd,0,mib*1048576);os.fsync(fd)
    finally:os.close(fd)
    run(['mkswap',SWAP]);write_owned(SWAP_UNIT_FILE,SWAP_TEXT)
    run(['systemctl','daemon-reload']);run(['systemctl','enable','--now',SWAP_UNIT])
    # No swapoff or rollback on failure: active data must never be discarded.
def timezone_preflight(zone):
    if zone and zone not in run(['timedatectl','list-timezones']).splitlines() and zone not in ['UTC','Etc/UTC']:raise RuntimeError('timezone-unavailable')
def jail_text(port,client):
    return '# NodeNook Public SSH protection\n[sshd]\nenabled = true\nbackend = systemd\nport = '+str(port)+'\nmaxretry = 5\nfindtime = 600\nbantime = 600\nignoreip = 127.0.0.1/8 ::1 '+client+'\n'
def fail2ban_preflight(o):
    client,actual_port=require_current_ssh(o['sshPort']);require_apt()
    # Preserve existing administrator jails. Existing active SSH jail needs no replacement.
    if shutil.which('fail2ban-client') and command(['fail2ban-client','status','sshd']).returncode==0:return 'preserve-existing-jail'
    if pathlib.Path(JAIL).exists() or pathlib.Path(JAIL).is_symlink():raise RuntimeError('existing-ssh-jail-configuration')
    for path in [pathlib.Path('/etc/fail2ban/jail.local'),*pathlib.Path('/etc/fail2ban/jail.d').glob('*')]:
        if path.is_file() and re.search(r'(?m)^\s*\[sshd\]\s*$',safe_file(str(path)) or ''):raise RuntimeError('administrator-ssh-jail-present')
    return client,actual_port
def install_fail2ban(o):
    client=fail2ban_preflight(o)
    if client=='preserve-existing-jail':return 'preserved-existing-jail'
    # Policy: installation is explicit. Keep any existing package configuration.
    if command(['dpkg-query','-W','-f=${Status}','fail2ban']).stdout.decode().strip()!='install ok installed':
        simulation=run(['apt-get','-s','--no-upgrade','--no-remove','--no-install-recommends','install','fail2ban'])
        if any(re.match(r'^Inst (openssh|systemd|network-manager|ufw|nftables|iptables|linux-image|netplan)',line) for line in simulation.splitlines()):raise RuntimeError('package-operation-would-change-critical-access-components')
        run(['apt-get','-o','DPkg::Lock::Timeout=60','-y','--no-upgrade','--no-remove','--no-install-recommends','install','fail2ban'])
    # Recheck after package extraction; never overwrite a newly supplied jail.
    current=safe_file(JAIL)
    if current is not None:raise RuntimeError('existing-ssh-jail-configuration')
    client,actual_port=client
    write_owned(JAIL,jail_text(actual_port,client));run(['fail2ban-client','-t'])
    run(['systemctl','enable','--now','fail2ban.service']);run(['fail2ban-client','reload'])
def ufw_is_active():
    if shutil.which('ufw') is None:raise RuntimeError('ufw-not-installed')
    lines=run(['ufw','status']).splitlines()
    return bool(lines and lines[0].strip()=='Status: active')
def require_active_ufw():
    if not ufw_is_active():raise RuntimeError('ufw-not-active-preserved')
def allow_ssh(o):
    _,actual_port=require_current_ssh(o['sshPort'])
    require_active_ufw()
    # Additive only. Never enable/reset/change policies/delete a rule or restart SSH.
    run(['ufw','allow',str(actual_port)+'/tcp','comment','NodeNook Public current SSH'])
def extended_inspect(options):
    state=inspect();warnings=[]
    try:
        saved=safe_file(NETWORK_FILE)
        state['bbrPersistence']='sysctl + guarded boot queue configured; unit enabled='+optional(['systemctl','is-enabled','nodenook-public-fq.service'])+'; active='+optional(['systemctl','is-active','nodenook-public-fq.service']) if saved==NETWORK_TEXT and safe_file(FQ_UNIT_FILE)==FQ_UNIT_TEXT and safe_file(FQ_HELPER)==FQ_BOOT and safe_file(MODULES_FILE)==MODULES_TEXT else 'not managed' if saved is None else 'unknown / partial or existing custom configuration'
    except Exception:state['bbrPersistence']='unknown / inaccessible'
    try:
        unit=safe_file(SWAP_UNIT_FILE)
        state['swapPersistence']='configured via systemd; enabled='+optional(['systemctl','is-enabled',SWAP_UNIT]) if unit==SWAP_TEXT else 'existing system configuration; not managed'
    except Exception:state['swapPersistence']='unknown / inaccessible'
    ssh=optional(['sshd','-T'])
    selected=[r for r in ssh.splitlines() if r.split(' ',1)[0] in ['port','permitrootlogin','passwordauthentication','pubkeyauthentication','maxauthtries','permitemptypasswords']]
    state['sshSecurity']='\n'.join(selected) if selected else 'unknown / sshd inspection requires privileges'
    state['updateStatus']='Cached package index, freshness not confirmed:\n'+optional(['apt','list','--upgradable'])[:8192] if shutil.which('apt') else 'unknown / apt unavailable'
    state['services']=[]
    try:
        data=json.loads(run(['systemctl','list-units','--type=service','--all','--no-pager','--output=json']))
        state['services']=[x['unit'] for x in data if isinstance(x.get('unit'),str) and re.fullmatch(r'[A-Za-z0-9][A-Za-z0-9_.@-]*\.service',x['unit'])][:80]
    except Exception:warnings.append('service list unavailable')
    state['ntpStatus']='configured NTP='+optional(['timedatectl','show','-p','NTP','--value'])+'; timesyncd='+optional(['systemctl','is-active','systemd-timesyncd.service'])+'; chrony='+optional(['systemctl','is-active','chrony.service'])+'; synchronized='+str(state['ntpSynchronized'])
    state['fail2ban']+='\nSSH jail: '+optional(['fail2ban-client','status','sshd'])[:2048]
    if shutil.which('ufw'):state['firewall']+='\nConfigured UFW rules:\n'+optional(['ufw','show','added'])[:4096]
    try:state['sshSessionPort']=require_current_ssh(options['sshPort'])[1]
    except Exception:state['sshSessionPort']=None
    state['serviceStatus']=None;state['serviceLogs']=None
    if options['serviceUnit']:
        unit=options['serviceUnit']
        status=optional(['systemctl','show',unit,'-p','LoadState','-p','ActiveState','-p','SubState','-p','UnitFileState',
            '-p','MainPID','-p','MemoryCurrent','-p','CPUUsageNSec','-p','FragmentPath'])[:8192]
        for row in status.splitlines():
            if not row.startswith('FragmentPath=/'):continue
            fragment=row.split('=',1)[1]
            paths=[fragment]
            if fragment.startswith('/usr/lib/systemd/'):paths.append(fragment[4:])
            owners=set()
            if shutil.which('dpkg-query'):
                for path in paths:
                    for line in optional(['dpkg-query','-S','--',path]).splitlines():
                        owner, separator, match=line.partition(': ')
                        if separator and match==path and re.fullmatch(r'[a-z0-9][a-z0-9+.-]*(?::[a-z0-9-]+)?',owner):owners.add(owner)
            if len(owners)==1:
                version=optional(['dpkg-query','-W','-f=${Status}\n${Version}',next(iter(owners))]).splitlines()
                if len(version)==2 and version[0]=='install ok installed' and re.fullmatch(r'[A-Za-z0-9.+:~_-]{1,160}',version[1]):
                    status+='\nPackageVersion='+version[1]
        state['serviceStatus']=status
        state['serviceLogs']=optional(['journalctl','--unit',unit,'--lines=60','--no-pager','--output=short-iso'])[-16384:]
    issues=[]
    if state['diskTotalBytes'] and state['diskAvailableBytes']/state['diskTotalBytes']<0.1:issues.append('root disk available below 10%')
    if state['memoryTotalBytes'] and state['memoryAvailableBytes']/state['memoryTotalBytes']<0.1:issues.append('memory available below 10%')
    if state['ntpSynchronized'] is not True:issues.append('time synchronization not confirmed')
    failed=optional(['systemctl','--failed','--no-legend','--no-pager'])
    if failed and not failed.startswith('unknown'):issues.append('failed units: '+failed[:1024])
    state['health']='; '.join(issues) if issues else 'No sampled resource or time-sync warnings (not a security audit)'
    state['bbrPreflightError']=None
    if not verify('enableBBR',state) or 'unit enabled=enabled' not in state['bbrPersistence']:
        try:bbr_preflight()
        except Exception as e:state['bbrPreflightError']=str(e)[:120]
    state['configurationWarnings']='; '.join(warnings)
    return state
M2_ACTIONS=['initialize','persistBBR','configureSwap','setTimezone','installFail2ban','allowSSHFirewall','refreshPackages','upgradePackages','serviceStart','serviceStop','serviceRestart']
def preflight_actions(action,o,state):
    actions=[]
    if action=='initialize':
        if o['persistentBBR']:actions.append('persistBBR')
        if o['swapMiB'] and state['swapBytes']==0:actions.append('configureSwap')
        if o['timezone'] and state['timezone']!=o['timezone']:actions.append('setTimezone')
        if o['enableNTP'] and state['ntpSynchronized'] is not True:actions.append('enableTimeSync')
        if o['installFail2ban']:actions.append('installFail2ban')
        if o['allowSSHFirewall']:actions.append('allowSSHFirewall')
    else:actions=[action]
    for step in actions:
        if step=='persistBBR':bbr_preflight()
        elif step=='configureSwap':
            if swap_preflight(o['swapMiB'])!='create':actions=[x for x in actions if x!='configureSwap']
        elif step=='setTimezone':
            if not o['timezone']:raise RuntimeError('timezone-required')
            timezone_preflight(o['timezone'])
        elif step=='installFail2ban':fail2ban_preflight(o)
        elif step=='allowSSHFirewall':
            require_current_ssh(o['sshPort'])
            require_active_ufw()
        elif step in ['refreshPackages','upgradePackages']:require_apt()
        elif step in ['serviceStart','serviceStop','serviceRestart']:require_service(o['serviceUnit'])
        elif step=='enableTimeSync':
            # Preserve a working third-party daemon; never replace chrony/ntpd.
            if any(command(['systemctl','is-active','--quiet',name]).returncode==0 for name in ['chrony','chronyd','ntp','ntpd']):
                if action=='initialize':actions=[x for x in actions if x!='enableTimeSync'];continue
                raise RuntimeError('existing-time-daemon-preserved')
            if not unit_loaded('systemd-timesyncd.service'):raise RuntimeError('timesyncd-not-installed')
    return actions
def apply_m2(action,o):
    if action=='persistBBR':persist_bbr()
    elif action=='configureSwap':create_swap(o['swapMiB'])
    elif action=='setTimezone':run(['timedatectl','set-timezone',o['timezone']])
    elif action=='installFail2ban':return install_fail2ban(o)
    elif action=='allowSSHFirewall':allow_ssh(o)
    elif action=='refreshPackages':run(['apt-get','-o','DPkg::Lock::Timeout=60','update'])
    elif action=='upgradePackages':run(['apt-get','-o','DPkg::Lock::Timeout=60','--download-only','--no-remove','-y','upgrade'])
    elif action in ['serviceStart','serviceStop','serviceRestart']:
        require_service(o['serviceUnit']);run(['systemctl',{'serviceStart':'start','serviceStop':'stop','serviceRestart':'restart'}[action],o['serviceUnit']])
    else:apply(action)
def verify_m2(action,o,state):
    if action=='persistBBR':return verify('enableBBR',state) and all(safe_file(path)==text for path,text in [(NETWORK_FILE,NETWORK_TEXT),(FQ_UNIT_FILE,FQ_UNIT_TEXT),(MODULES_FILE,MODULES_TEXT),(FQ_HELPER,FQ_BOOT)]) and optional(['systemctl','is-enabled','nodenook-public-fq.service'])=='enabled' and optional(['systemctl','is-active','nodenook-public-fq.service'])=='active'
    if action=='configureSwap':return state['swapBytes']>0 and (SWAP in pathlib.Path('/proc/swaps').read_text() and optional(['systemctl','is-enabled',SWAP_UNIT])=='enabled')
    if action=='setTimezone':return state['timezone']==o['timezone'] or (o['timezone']=='UTC' and state['timezone']=='Etc/UTC')
    if action=='installFail2ban':return command(['fail2ban-client','status','sshd']).returncode==0
    if action=='allowSSHFirewall':
        _,actual_port=require_current_ssh(o['sshPort'])
        if not ufw_is_active():return False
        rule=r'^ufw allow '+str(actual_port)+r'/tcp(?:\s+comment\s+.+)?$'
        return any(re.fullmatch(rule,line.strip()) for line in run(['ufw','show','added']).splitlines())
    if action=='refreshPackages':return True # apt-get successful completion is index refresh evidence only.
    if action=='upgradePackages':return True # download completion, never claims installed updates.
    if action in ['serviceStart','serviceRestart']:return run(['systemctl','show',o['serviceUnit'],'-p','ActiveState','--value'])=='active'
    if action=='serviceStop':return run(['systemctl','show',o['serviceUnit'],'-p','ActiveState','--value']) in ['inactive','failed']
    return verify(action,state)
def acquire_write_lock():
    path='/run/nodenook-public-maintenance.lock';safe_parent(path)
    fd=os.open(path,os.O_CREAT|os.O_RDWR|os.O_NOFOLLOW,0o600)
    st=os.fstat(fd)
    if not stat.S_ISREG(st.st_mode) or st.st_uid!=0 or st.st_mode&0o077 or st.st_nlink!=1:
        os.close(fd);raise RuntimeError('unsafe-maintenance-lock')
    try:fcntl.flock(fd,fcntl.LOCK_EX|fcntl.LOCK_NB)
    except Exception:os.close(fd);raise RuntimeError('maintenance-already-running-read-before-retry')
    return fd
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
def main_m2(request):
    mutation=False;state=None;steps=[];lockfd=None
    try:
        o=validate_options(request.get('options',{}));action=request.get('action')
        state=extended_inspect(o)
        if action=='inspect':read_application_details(o['serviceUnit'],state)
        else:
            if os.geteuid()!=0:raise PermissionError('root-or-passwordless-sudo-required')
            if action not in M2_ACTIONS+['enableBBR','setTimezoneUTC','enableTimeSync','startFail2ban'] or not time.time()<request.get('expiresAt',0)<=time.time()+300:raise PermissionError('authorization-expired')
            lockfd=acquire_write_lock()
            actions=preflight_actions(action,o,state)
            if time.time()>=request.get('expiresAt',0):raise PermissionError('authorization-expired')
            for step in actions:
                # Grant permits this whole bounded run, not new operations on expiry/retry.
                mutation=True;result=apply_m2(step,o);state=extended_inspect(o)
                if not verify_m2(step,o,state):raise RuntimeError('write-readback-failed:'+step)
                steps.append(dict(title=step,state='preserved' if result=='preserved-existing-jail' else 'confirmed',detail='existing SSH jail retained; current-port coverage not changed or certified' if result=='preserved-existing-jail' else 'actual state read back' if step not in ['refreshPackages','upgradePackages'] else 'index refreshed' if step=='refreshPackages' else 'packages downloaded; not installed'))
            if not actions:steps.append(dict(title='initialize',state='preserved',detail='existing configuration retained; no changes required'))
        print(json.dumps(dict(schema=1,success=True,outcome='confirmed' if mutation else 'read',snapshot=state,steps=steps)))
    except Exception as e:
        if mutation:
            try:state=extended_inspect(o)
            except Exception:state=None
        steps.append(dict(title=str(request.get('action','inspect')),state='unknown' if mutation else 'rejected',detail=str(e)[:160]))
        print(json.dumps(dict(schema=1,success=False,outcome='unknown' if mutation else 'rejected',error=str(e)[:160],snapshot=state,steps=steps)))
    finally:
        if lockfd is not None:os.close(lockfd)

