#!/usr/bin/env python3
"""Local no-tap comparison. Refuses to run when processing was explicitly enabled."""
from pathlib import Path
import subprocess,os,signal,time,json,getpass
root=Path(__file__).resolve().parents[1]
setting=subprocess.run(['defaults','read','local.appmixer.prototype','AppMixer.ProcessingEnabled'],capture_output=True,text=True)
if setting.returncode==0 and setting.stdout.strip() in ('1','true','YES'):raise SystemExit('Pause processing before measuring idle; no app was stopped.')
def pids():
    r=subprocess.run(['pgrep','-x','AppMixer'],capture_output=True,text=True)
    return [int(v) for v in r.stdout.split()]
def stop_ours():
    for pid in pids():
        command=subprocess.check_output(['ps','-p',str(pid),'-o','command='],text=True).strip()
        if not command.startswith(str(root)+'/build/'):raise SystemExit('Another AppMixer outside this task is running; left untouched.')
        os.kill(pid,signal.SIGTERM)
    for _ in range(30):
        if not pids():return
        time.sleep(0.1)
    raise SystemExit('AppMixer did not stop; no force kill performed.')
for stage,path in [('baseline',root/'build/baseline/AppMixer.app'),('final',root/'build/AppMixer.app')]:
    stop_ours()
    subprocess.run(['/usr/bin/open','-n',str(path)],env={'HOME':str(Path.home()),'USER':getpass.getuser(),'PATH':'/usr/bin:/bin:/usr/sbin:/sbin'},check=True)
    time.sleep(5)
    found=pids()
    if len(found)!=1:raise SystemExit('Expected one task AppMixer process.')
    pid=found[0]
    data=json.loads(subprocess.check_output(['python3',str(root/'scripts/measure-idle.py'),str(pid),'20'],text=True))
    data['warmup_s']=5
    (root/'build'/stage/'idle-controlled.json').write_text(json.dumps(data,indent=2)+'\n')
    print(stage,json.dumps(data),flush=True)
print('Final local .app left running without audio processing.',flush=True)
