#!/usr/bin/env python3
"""Optional interactive local configuration. Never executes agent tasks or requests approvals."""
import datetime,json,os,pathlib,shlex,shutil,stat,sys,tempfile
H=pathlib.Path.home()
S=H/"Applications/AgentOrb-runtime"
if not S.is_dir() or S.is_symlink() or not (S/".agentorb-owner").is_file() or (S/".agentorb-owner").is_symlink(): sys.exit("Run install.command first.")
def yes(s): return input(s+" [y/N] ").strip().lower() in ("y","yes")
def put(p,data):
    if p.is_symlink() or (p.exists() and not p.is_file()): raise ValueError("拒绝覆盖非普通文件："+str(p))
    p.parent.mkdir(mode=0o700,parents=True,exist_ok=True)
    fd,tmp=tempfile.mkstemp(prefix=".orb-",dir=p.parent)
    try:
        with os.fdopen(fd,"w",encoding="utf-8") as f:f.write(data)
        os.chmod(tmp,0o600);os.replace(tmp,p)
    finally:
        if os.path.exists(tmp):os.unlink(tmp)
def choose(name,paths):
    for p in [shutil.which(name),*paths]:
        if p and pathlib.Path(p).is_file() and os.access(p,os.X_OK):
            if yes("发现 "+name+"："+str(p)+"，使用它？"):return str(pathlib.Path(p).resolve())
    p=input("输入 "+name+" 的绝对路径；没有就直接回车：").strip()
    if not p:return None
    q=pathlib.Path(p).expanduser()
    if not q.is_absolute() or not q.is_file() or not os.access(q,os.X_OK):raise ValueError("不是可执行的绝对路径")
    return str(q.resolve())
def read_config(p):
    if p.is_symlink() or (p.exists() and not p.is_file()):raise ValueError("非普通配置文件，停止："+str(p))
    if not p.exists():return {}
    d=json.loads(p.read_text(encoding="utf-8"))
    if not isinstance(d,dict):raise ValueError("配置格式不匹配，保持原样")
    return d
def save_config(p,d):
    if p.exists():
        b=p.with_name(p.name+".orb-backup-"+datetime.datetime.now().strftime("%Y%m%d-%H%M%S-%f"))
        shutil.copy2(p,b);os.chmod(b,0o600);print("原配置备份："+str(b))
    put(p,json.dumps(d,ensure_ascii=False,indent=2)+"\n")
def hook(provider):
    return {"type":"command","command":shlex.join([sys.executable,str(S/"widget/lifecycle-status.py"),provider]),"timeout":3}
def codex_hooks():
    p=H/".codex/hooks.json"; d=read_config(p)
    hs=d.setdefault("hooks",{})
    if not isinstance(hs,dict):raise ValueError("Codex Hook 格式未知，未写入")
    for k in ("UserPromptSubmit","Stop","Interrupt","SessionEnd"):
        group=hs.setdefault(k,[])
        if not isinstance(group,list):raise ValueError("Codex Hook 格式未知，未写入")
        if any("lifecycle-status.py" in json.dumps(x) for x in group):
            if any(str(S) in json.dumps(x) for x in group):continue
            raise ValueError("发现其他版本的状态 Hook；为避免重复，不改配置")
        group.append({"hooks":[hook("GPT")]})
    save_config(p,d)
def gemini_hooks():
    p=H/".gemini/config/hooks.json";d=read_config(p)
    name="agentorb-beta-status"
    if name in d:
        print("已存在分享版 Hook，未覆盖。");return
    if any("lifecycle-status.py" in json.dumps(v) for v in d.values()):
        raise ValueError("检测到已有其他版本状态 Hook；为避免重复，不改配置")
    d[name]={"enabled":True,"PreInvocation":[hook("Gemini")],"Stop":[hook("Gemini")]}
    save_config(p,d)
if yes("启用你自己的订阅额度查询？仅执行 CLI 额度查询，不生成内容"):
    try:
        a=choose("agy",[str(H/".local/bin/agy"),"/opt/homebrew/bin/agy","/usr/local/bin/agy"])
        c=choose("codex",["/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex","/Applications/Codex.app/Contents/Resources/codex-cli/bin/codex","/opt/homebrew/bin/codex","/usr/local/bin/codex"])
        providers={k:v for k,v in {"agy":a,"codex":c}.items() if v}
        if providers:
            b=S/"bin"; b.mkdir(mode=0o700,exist_ok=True)
            for name,path in providers.items():
                dest=b/name
                if dest.is_symlink():
                    if dest.resolve()!=pathlib.Path(path):raise ValueError("Existing CLI link differs; remove only the beta link before changing.")
                elif dest.exists():raise ValueError("Refusing to overwrite existing executable")
                else:dest.symlink_to(path)
            put(S/"providers.json",json.dumps(providers));put(S/"quota-enabled","yes")
        else:print("没有可用 CLI，额度继续显示未知。")
    except (OSError,ValueError) as e:print("额度连接未完成："+str(e))
for name,fn in [("Codex CLI",codex_hooks),("Antigravity",gemini_hooks)]:
    if yes("添加 "+name+" 状态 Hook？仅记录匿名状态和时间；保留现有配置并备份"):
        try:fn()
        except (OSError,ValueError) as e:print("未修改："+str(e))
if yes("允许浮球读取 ~/Documents/Codex 下自愿报告的 .agentflow-work-status 标记？不会读取文档内容"):
    put(S/"work-marker-scan-enabled","yes")
if yes("Allow local read-only Antigravity status database access? Only status columns, never prompts or outputs"):
    put(S/"ag-status-enabled","yes")
print("Configuration finished. Cloud GPT Work is report-only, not globally tracked.")
