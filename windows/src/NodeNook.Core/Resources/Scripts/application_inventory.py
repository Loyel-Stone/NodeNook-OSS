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
