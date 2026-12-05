import Foundation
import Testing
@testable import NodeNookCore

@Suite("Fixed Linux maintenance and initialization")
struct LinuxMaintenanceTests {
    @Test func configurableActionsBindOptionsAndRejectInjectedInput() throws {
        let now = Date()
        let options = MaintenanceOptions(persistentBBR: true, swapMiB: 1024, timezone: "Asia/Shanghai", serviceUnit: "example.service")
        try options.validate()
        let grant = MaintenanceAuthorization(targetID: "synthetic-target", hostKey: "synthetic-pin", action: .initialize,
            expiresAt: now.addingTimeInterval(120), options: options)
        _ = try PublicServerMaintenance.writeCommand(action: .initialize, authorization: grant, targetID: grant.targetID, hostKey: grant.hostKey, now: now, options: options)
        var changed = options; changed.swapMiB = 4096
        #expect(throws: PublicMaintenanceError.self) {
            try PublicServerMaintenance.writeCommand(action: .initialize, authorization: grant, targetID: grant.targetID, hostKey: grant.hostKey, now: now, options: changed)
        }
        let unbound = MaintenanceAuthorization(targetID: grant.targetID, hostKey: grant.hostKey, action: .initialize, expiresAt: grant.expiresAt)
        #expect(throws: PublicMaintenanceError.self) {
            try PublicServerMaintenance.writeCommand(action: .initialize, authorization: unbound, targetID: grant.targetID, hostKey: grant.hostKey, now: now, options: options)
        }
        for unit in ["--system.service", "x.service;reboot", "../ssh.service", "example.socket"] {
            #expect(throws: (any Error).self) { try MaintenanceOptions(serviceUnit: unit).validate() }
        }
        for timezone in ["../etc/shadow", "UTC;reboot", "Europe/../London"] {
            #expect(throws: (any Error).self) { try MaintenanceOptions(timezone: timezone).validate() }
        }
        #expect(throws: (any Error).self) { try MaintenanceOptions(swapMiB: 8192).validate() }
    }

    @Test func readCommandInvokesExactlyOneInspectionAndPreservesQuotedSSHSession() throws {
        let generated = try PublicServerMaintenance.readCommand(options: MaintenanceOptions(serviceUnit: "example.service"))
        let input = try JSONSerialization.data(withJSONObject: ["command": generated, "defaultCommand": PublicServerMaintenance.readCommand])
        _ = try python(#"""
import ast,json,shlex,sys
value=json.loads(sys.stdin.read())
for key in ['command','defaultCommand']:
 argv=shlex.split(value[key]);source=argv[argv.index('-c')+1];tree=ast.parse(source)
 calls=[n for n in tree.body if isinstance(n,ast.Expr) and isinstance(n.value,ast.Call) and isinstance(n.value.func,ast.Name) and n.value.func.id=='main_m2']
 assert len(calls)==1, 'a read must emit one JSON document'
 seen=[]
 stub=ast.parse("def main_m2(request):\n seen.append(request)\n print(json.dumps({'schema':1,'success':True,'outcome':'read'}))").body[0]
 body=[stub if isinstance(n,ast.FunctionDef) and n.name=='main_m2' else n for n in tree.body]
 env={'seen':seen}
 import io,contextlib
 output=io.StringIO()
 with contextlib.redirect_stdout(output):exec(compile(ast.Module(body=body,type_ignores=[]),'generated-read-command','exec'),env)
 assert len(seen)==1 and seen[0]['action']=='inspect'
 assert len(output.getvalue().splitlines())==1
 assert json.loads(output.getvalue())['outcome']=='read'
 if key=='command':assert seen[0]['options']['serviceUnit']=='example.service'
 assert argv[-1]=='$SSH_CONNECTION'
"""#, data: input)
    }

    @Test func initializationPreflightsBeforeWritesAndPreservesSaneExistingState() throws {
        _ = try engine(#"""
o=validate_options(dict(persistentBBR=False,swapMiB=1024,timezone='',enableNTP=True))
state=dict(swapBytes=1024,timezone='UTC',ntpSynchronized=True)
assert preflight_actions('initialize',o,state)==[]
# Existing chrony is retained, not stopped or replaced.
command=lambda args:types.SimpleNamespace(returncode=0 if args[-1]=='chrony' else 1)
state['ntpSynchronized']=False
assert preflight_actions('initialize',o,state)==[]
# A conflict is found before any mutation is invoked.
writes=[]
bbr_preflight=lambda:(_ for _ in ()).throw(RuntimeError('administrator-sysctl-conflict'))
apply_m2=lambda *args:writes.append(args)
try:preflight_actions('initialize',validate_options(dict(persistentBBR=True)),state)
except RuntimeError as e:assert str(e)=='administrator-sysctl-conflict'
else:raise AssertionError('unknown BBR override accepted')
assert writes==[]
"""#)
    }

    @Test func partialInitializationReportsActualReadbackWithoutRetryAndLockConflictsReject() throws {
        _ = try engine(#"""
state=dict(observed='readback');calls=[]
extended_inspect=lambda o:dict(state)
preflight_actions=lambda *args:['persistBBR','configureSwap']
acquire_write_lock=lambda:99
os=types.SimpleNamespace(geteuid=lambda:0,close=lambda fd:calls.append(('close',fd)))
def operation(action,o):
 calls.append(action)
 if action=='configureSwap':state['observed']='partial';raise RuntimeError('partial-write')
apply_m2=operation
verify_m2=lambda *args:True
out=io.StringIO()
with contextlib.redirect_stdout(out):main_m2(dict(action='initialize',options={},expiresAt=time.time()+120))
reply=json.loads(out.getvalue())
assert reply['outcome']=='unknown' and reply['success'] is False
assert reply['snapshot']['observed']=='partial'
assert calls.count('persistBBR')==1 and calls.count('configureSwap')==1
assert reply['steps'][0]['state']=='confirmed' and reply['steps'][-1]['state']=='unknown'
assert calls[-1]==('close',99)
calls.clear()
acquire_write_lock=lambda:(_ for _ in ()).throw(RuntimeError('maintenance-already-running-read-before-retry'))
out=io.StringIO()
with contextlib.redirect_stdout(out):main_m2(dict(action='initialize',options={},expiresAt=time.time()+120))
assert json.loads(out.getvalue())['outcome']=='rejected' and calls==[]
"""#)
    }

    @Test func persistentBBRUsesOwnedFilesAndGuardedBootQueueWithoutOverwritingCustomState() throws {
        _ = try engine(#"""
calls=[];written={}
bbr_preflight=lambda:calls.append('preflight')
apply=lambda action:calls.append(action)
safe_file=lambda path:None
write_owned=lambda path,text,allowed=None:written.setdefault(path,text)
run=lambda args:calls.append(args) or ''
persist_bbr()
assert NETWORK_FILE in written and MODULES_FILE in written and FQ_UNIT_FILE in written and FQ_HELPER in written
assert ['systemctl','enable','--now','nodenook-public-fq.service'] in calls
assert 'net.ipv4.tcp_congestion_control = bbr' in written[NETWORK_FILE]
assert 'systemd-sysctl.service' in written[FQ_UNIT_FILE]
# Boot helper is executed against process spies only.
boot=ast.parse(FQ_BOOT)
body=[n for n in boot.body if not isinstance(n,(ast.Import,ast.ImportFrom))]
def boot_check(root):
 commands=[]
 def process(args,**kwargs):
  commands.append(args)
  if args[0]=='sysctl':return types.SimpleNamespace(returncode=0,stdout=b'fq\n')
  if args[0]=='ip':value=[{'dev':'eth0'}]
  elif 'filter' in args:value=[]
  elif 'show' in args:value=[root if not any('replace' in c for c in commands) else {'root':True,'kind':'fq','handle':'8001:'}]
  else:value=[]
  return types.SimpleNamespace(returncode=0,stdout=json.dumps(value).encode())
 env=dict(os=types.SimpleNamespace(environ={}),json=json,re=re,subprocess=types.SimpleNamespace(run=process,PIPE=-1,DEVNULL=-3))
 try:exec(compile(ast.Module(body=body,type_ignores=[]),'guarded-fq-boot','exec'),env)
 except RuntimeError:return commands,False
 return commands,True
commands,ok=boot_check({'root':True,'kind':'fq_codel','handle':'0:','options':{'limit':123}})
assert not ok and not any('replace' in args for args in commands)
for kind in ['noqueue','pfifo_fast']:
 commands,ok=boot_check({'root':True,'kind':kind,'handle':'0:'})
 assert ok and ['tc','qdisc','replace','dev','eth0','root','fq'] in commands
# Exact owned-file text checks precede any file-system mutation.
safe_parent=lambda path:None
safe_file=lambda path:'administrator content'
try:globals()['write_owned_original'](NETWORK_FILE,NETWORK_TEXT)
except RuntimeError as e:assert str(e)=='unknown-owned-configuration'
else:raise AssertionError('unknown content overwritten')
"""#)
    }

    @Test func queuePlannerKeepsStockMultiqueueAndRejectsCustomTrafficControl() throws {
        _ = try engine(#"""
qdisc=lambda kind,handle='0:',**kw:dict(kind=kind,handle=handle,**kw)
def command_for(values,filter_parent=None):
 def fake(args):
  if args[0]=='ip' and 'link' in args:return json.dumps([dict(link_type='ether',mtu=9000)])
  if args[0]=='ip':return json.dumps([dict(dev='eth0')])
  if 'filter' in args:return json.dumps([{'kind':'flower'}] if args[-1]==filter_parent else [])
  return json.dumps(values)
 global run
 run=fake
 return queue_change()
pfifo=qdisc('pfifo_fast',root=True,options=dict(bands=3,priomap=[1,2,2,2,1,2,0,0,1,1,1,1,1,1,1,1],multiqueue=False))
assert command_for([pfifo])==['tc','qdisc','replace','dev','eth0','root','fq']
defaults=dict(limit=10240,flows=1024,quantum=9014,target=5000,interval=100000,memory_limit=33554432,ecn=True,drop_batch=64)
assert command_for([qdisc('fq_codel',root=True,options=defaults)])[-1]=='fq'
mq=[qdisc('mq',root=True),qdisc('pfifo_fast',parent=':1'),qdisc('fq_codel',parent=':2',options=defaults)]
assert command_for(mq)[-3:]==['handle','7e00:','mq']
assert command_for([qdisc('mq','7e00:',root=True),qdisc('fq',parent='7e00:1'),qdisc('fq',parent='7e00:2')]) is None
for rows,filters,code in [
 ([qdisc('pfifo_fast','100:',root=True)],None,'existing-interface-queue-not-default'),
 ([dict(pfifo,options=dict(pfifo['options'],multiqueue=True))],None,'existing-interface-queue-not-default'),
 ([qdisc('fq_codel',root=True,options=dict(defaults,limit=123))],None,'existing-interface-queue-not-default'),
 ([qdisc('cake',root=True)],None,'existing-interface-queue-not-supported'),
 ([qdisc('pfifo_fast',root=True),qdisc('clsact','ffff:')],None,'existing-interface-filter'),
 ([qdisc('pfifo_fast',root=True)],'root','existing-interface-filter'),
 (mq,':2','existing-interface-filter'),
 ([mq[0],mq[2]],None,'existing-interface-queue-not-default'),
]:
 try:command_for(rows,filters)
 except RuntimeError as e:assert str(e)==code,(e,code)
 else:raise AssertionError('unsafe replacement admitted')
"""#)
    }

    @Test func swapAndSSHProtectionPreserveExistingResourcesAndUseActualNATPort() throws {
        _ = try engine(#"""
SSH_SESSION='192.0.2.5 50000 10.0.0.4 22'
assert require_current_ssh(2222)==('192.0.2.5',22)
assert require_current_ssh(2222)[1]==22 and require_current_ssh(2222)[1]!=2222
commands=[]
run=lambda args:commands.append(args) or ('Status: active' if args==['ufw','status'] else '')
shutil=types.SimpleNamespace(which=lambda name:'/usr/sbin/'+name)
allow_ssh(validate_options(dict(sshPort=2222)))
assert ['ufw','allow','22/tcp','comment','NodeNook Public current SSH'] in commands
assert not any('enable' in args or 'reset' in args or 'delete' in args for args in commands)
assert 'ignoreip = 127.0.0.1/8 ::1 192.0.2.5' in jail_text(22,'192.0.2.5')
# Existing active swap is kept; no creation or swapoff is attempted.
class ExistingSwapPath:
 def __init__(self,p):self.p=p
 def read_text(self):return 'Filename Type Size Used Priority\n/existing file 1048576 0 -2\n'
pathlib=types.SimpleNamespace(Path=ExistingSwapPath)
assert swap_preflight(1024)=='preserve-existing-swap'
# Fresh install must not call an absent fail2ban binary before installation.
class EmptyPath:
 def __init__(self,p):self.p=p
 def exists(self):return False
 def is_symlink(self):return False
 def is_file(self):return False
 def glob(self,p):return []
pathlib=types.SimpleNamespace(Path=EmptyPath)
require_apt=lambda:None
shutil=types.SimpleNamespace(which=lambda name:None if name=='fail2ban-client' else '/usr/bin/'+name)
command=lambda args:(_ for _ in ()).throw(AssertionError('absent fail2ban-client invoked'))
assert fail2ban_preflight(validate_options(dict(sshPort=2222)))==('192.0.2.5',22)
"""#)
    }

    @Test func genericServicesBlockCriticalAliasesAndUpdatesNeverInstallOrReboot() throws {
        _ = try engine(#"""
unit_loaded=lambda unit:True
for unit in ['ssh.service','sshd@main.service','NetworkManager.service','systemd-networkd.service','ufw.service','fail2ban.service','x-ui.service','warp-svc.service','wg-quick@wg0.service']:
 try:require_service(unit)
 except RuntimeError:pass
 else:raise AssertionError('critical unit admitted: '+unit)
run=lambda args:'ssh.service alias.service' if 'Names' in args else '/usr/sbin/sshd'
try:require_service('innocent-alias.service')
except RuntimeError:pass
else:raise AssertionError('critical alias admitted')
commands=[]
run=lambda args:commands.append(args) or ''
apply_m2('upgradePackages',validate_options({}))
assert len(commands)==1 and '--download-only' in commands[0] and '--no-remove' in commands[0]
assert not any(x in commands[0] for x in ['dist-upgrade','full-upgrade','reboot','install'])
"""#)
    }

    @Test func sshFirewallReadbackRequiresActiveUFWAndExactRule() throws {
        _ = try engine(#"""
SSH_SESSION='192.0.2.5 50000 10.0.0.4 22'
o=validate_options(dict(sshPort=2222))
shutil=types.SimpleNamespace(which=lambda _: '/usr/sbin/ufw')
status='Status: inactive\nRule comment: Status: active'
rules='ufw allow 22/tcp'
calls=[]
def fake_run(args):
 calls.append(args)
 if args==['ufw','status']:return status
 if args==['ufw','show','added']:return rules
 raise AssertionError(args)
run=fake_run
try:preflight_actions('allowSSHFirewall',o,{})
except RuntimeError as e:assert str(e)=='ufw-not-active-preserved'
else:raise AssertionError('an inactive firewall passed preflight')
assert not verify_m2('allowSSHFirewall',o,{})
assert ['ufw','show','added'] not in calls
status='Status: active\n\nTo Action From'
rules="ufw deny 80/tcp comment 'ufw allow 22/tcp'"
assert not verify_m2('allowSSHFirewall',o,{})
rules='ufw allow 22/tcp comment "NodeNook Public current SSH"'
assert preflight_actions('allowSSHFirewall',o,{})==['allowSSHFirewall']
assert verify_m2('allowSSHFirewall',o,{})
shutil=types.SimpleNamespace(which=lambda _: None)
try:preflight_actions('allowSSHFirewall',o,{})
except RuntimeError as e:assert str(e)=='ufw-not-installed'
else:raise AssertionError('an absent firewall passed preflight')
# A command that returned success is not enough: an inactive readback must
# leave the operation unknown, with no confirmed step and no retry.
shutil=types.SimpleNamespace(which=lambda _: '/usr/sbin/ufw')
extended_inspect=lambda _: {}
applied=[]
def fake_apply(step, opts):
 global status
 applied.append(step)
 status='Status: inactive'
apply_m2=fake_apply
os=types.SimpleNamespace(geteuid=lambda:0,close=lambda _:None)
acquire_write_lock=lambda:3
capture=io.StringIO()
with contextlib.redirect_stdout(capture):
 main_m2(dict(action='allowSSHFirewall',options=dict(sshPort=2222),expiresAt=time.time()+60))
reply=json.loads(capture.getvalue())
assert applied==['allowSSHFirewall']
assert reply['success'] is False and reply['outcome']=='unknown'
assert reply['steps'][0]['state']=='unknown'
"""#)
    }


    @Test func dockerReadsBoundedLocalListsAndSkipsStoppedResources() throws {
        _ = try engine(#"""
calls=[]
shutil.which=lambda name:'/usr/bin/docker' if name=='docker' else None
os.environ['DOCKER_HOST']='tcp://192.0.2.99:2375'
os.environ['DOCKER_CONTEXT']='not-the-test-daemon'
def probe(args,env=None):
 calls.append(args)
 assert args[:3]==['/usr/bin/docker','--host','unix:///var/run/docker.sock']
 assert 'DOCKER_HOST' not in env and 'DOCKER_CONTEXT' not in env
 if args[3]=='ps':
  assert '--all' in args and args[args.index('--last')+1]=='41'
  assert all(key not in args[-1] for key in ['.Command','.Labels','.Mounts'])
  return 'available','\n'.join(map(json.dumps,[
   dict(id='a'*12,name='panel',state='running',image='docker.io/portainer/portainer-ce:2.20.3'),
   dict(id='b'*12,name='web',state='exited',image='registry.example/web:latest')]))
 assert args[3]=='stats' and '--no-stream' in args and args[-1]=='a'*12 and 'b'*12 not in args
 return 'available',json.dumps(dict(id='a'*12,cpu='0.2%',memory='20MiB / 1GiB'))
application_probe=probe
snapshot={}
read_application_details('docker.service',snapshot)
assert snapshot=={} and calls==[]
snapshot={'serviceStatus':'LoadState=loaded\nActiveState=active'}
read_application_details('docker.service',snapshot)
value=snapshot['docker']
assert value['access']=='available' and len(calls)==2
assert value['containers'][0]==dict(id='a'*12,name='panel',state='running',portainer=True,cpu='0.2%',memory='20MiB / 1GiB')
assert value['containers'][1]['state']=='exited' and 'cpu' not in value['containers'][1]
assert 'registry.example' not in json.dumps(value)
application_probe=lambda *_,**__:('permissionDenied','')
assert docker_snapshot()['access']=='permissionDenied'
application_probe=lambda *_,**__:('available','')
assert docker_snapshot()['containers']==[] and docker_snapshot()['access']=='available'
application_probe=lambda *_,**__:('available','unexpected format')
assert docker_snapshot()['access']=='unknown'
"""#)
    }

    @Test func certbotReadsPublicCertificateFilesAndObservedTimersOnly() throws {
        _ = try engine(#"""
calls=[]
shutil.which=lambda name:'/usr/bin/openssl' if name=='openssl' else None
def probe(args,env=None):
 calls.append(args)
 if args[0]=='systemctl':
  return 'available','Id=certbot.timer\nLoadState=loaded\nActiveState=active\nUnitFileState=enabled\nNextElapseUSecRealtime=Tomorrow\n\nId=certbot-renew.timer\nLoadState=not-found\n'
 assert args[1]=='x509' and args[3].endswith('/site.example/cert1.pem')
 assert args[-2:]==['-noout','-enddate']
 return 'available','notAfter=Jan 31 12:00:00 2027 GMT\n'
application_probe=probe
with tempfile.TemporaryDirectory() as folder:
 root=pathlib.Path(folder).resolve()
 archive=root/'archive'/'site.example'
 archive.mkdir(parents=True)
 public=archive/'cert1.pem'
 public.write_text('synthetic public certificate')
 key=archive/'privkey1.pem'
 key.write_text('must not access this file')
 live=root/'live'/'site.example'
 live.mkdir(parents=True)
 (live/'cert.pem').symlink_to(public)
 other=root/'live'/'wrong.example'
 other.mkdir()
 (other/'cert.pem').symlink_to(key)
 value=certbot_snapshot(str(root))
 assert value['certificates']==[dict(name='site.example',expires='Jan 31 12:00:00 2027 GMT')]
 assert value['access']=='unknown' and len(value['timers'])==1
 assert value['timers'][0]['id']=='certbot.timer' and value['timers'][0]['installation']=='enabled'
 assert len(calls)==2 and 'privkey' not in repr(calls)
 original=os.scandir
 def denied(_):raise PermissionError()
 os.scandir=denied
 try: assert certbot_snapshot(str(root))['access']=='permissionDenied'
 finally: os.scandir=original
"""#)
    }

    private func engine(_ scenario: String) throws -> Data {
        let data = try JSONSerialization.data(withJSONObject: ["source": PublicServerMaintenance.source, "scenario": scenario])
        return try python(#"""
import ast,contextlib,io,json,re,sys,time,types
payload=json.loads(sys.stdin.read())
env={}
exec(compile(payload['source'],'fixed-linux-engine','exec'),env)
env.update(ast=ast,contextlib=contextlib,io=io,json=json,re=re,time=time,types=types)
env['write_owned_original']=env['write_owned']
exec(compile(payload['scenario'],'synthetic-maintenance-scenario','exec'),env)
"""#, data: data)
    }
    private func python(_ script: String, data: Data) throws -> Data {
        let process = Process(), input = Pipe(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = ["-I", "-c", script]
        process.standardInput = input; process.standardOutput = output
        try process.run()
        try input.fileHandleForWriting.write(contentsOf: data); try input.fileHandleForWriting.close()
        let value = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
        return value
    }
}
