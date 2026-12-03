#!/usr/bin/env python3
"""Process CPU time delta / elapsed wall time; no audio or UI automation."""
import subprocess,time,json,sys,datetime
pid=int(sys.argv[1]);duration=int(sys.argv[2]) if len(sys.argv)>2 else 20

def snap():
    raw=subprocess.check_output(['ps','-p',str(pid),'-o','time=,rss='],text=True).strip().split()
    fields=raw[0].split(':'); seconds=sum(float(v)*60**i for i,v in enumerate(reversed(fields)))
    return seconds,int(raw[1])
start=snap();begin=time.monotonic(); samples=[]
for i in range(duration):
    time.sleep(1);samples.append(snap())
end=time.monotonic();finish=samples[-1]
print(json.dumps({'timestamp':datetime.datetime.now().astimezone().isoformat(),'pid':pid,'scenario':'idle, processing disabled, menu closed','duration_s':round(end-begin,3),'cpu_time_s':round(finish[0]-start[0],3),'cpu_one_core_percent':round(100*(finish[0]-start[0])/(end-begin),3),'rss_kib_min':min(x[1] for x in samples),'rss_kib_max':max(x[1] for x in samples),'cpu_timer_resolution_s':0.01},indent=2))
