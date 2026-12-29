import pathlib,tempfile,time,json,sys
import claude_observer as c
now=time.time();rows=[]
def row(title,events,quota=False,age=0):
 with tempfile.TemporaryDirectory() as t:
  root=pathlib.Path(t)/"state";sid="synthetic/session"
  for ev,extra in events:c.ingest_hook(root,{"session_id":sid,"hook_event_name":ev,**extra},now-age)
  if quota:c.ingest_statusline(root,{"session_id":sid,"rate_limits":{"five_hour":{"used_percentage":23.5,"resets_at":now+3600},"seven_day":{"used_percentage":41.2,"resets_at":now+7*86400}}},now)
  rows.append({"title":title,"snapshot":c.snapshot(root,now)})
row("未报告",[])
row("工作中",[("UserPromptSubmit",{})],True)
row("待确认",[("UserPromptSubmit",{}),("PermissionRequest",{})],True)
row("执行结束",[("UserPromptSubmit",{}),("Stop",{})],True)
row("额度受限",[("StopFailure",{"error":"rate_limit"})])
row("失败",[("StopFailure",{"error":"server_error"})])
row("已停止",[("Interrupt",{})])
row("过期未知",[("UserPromptSubmit",{})],False,901)
pathlib.Path(sys.argv[1]).write_text(json.dumps(rows,ensure_ascii=False,indent=2))
