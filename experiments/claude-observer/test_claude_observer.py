import json,os,pathlib,tempfile,unittest,subprocess,sys
import claude_observer as c
class Observer(unittest.TestCase):
 def setUp(self):
  self.t=tempfile.TemporaryDirectory();self.r=pathlib.Path(self.t.name)/"state";self.n=1800000000
 def tearDown(self):self.t.cleanup()
 def hook(self,event,s="alpha",dt=0,**kwargs):return c.ingest_hook(self.r,{"session_id":s,"hook_event_name":event,**kwargs},self.n+dt)
 def view(self,dt=0):return c.snapshot(self.r,self.n+dt)
 def quota(self,p,s="alpha",dt=0):return c.ingest_statusline(self.r,{"session_id":s,"rate_limits":p,"cwd":"/private/test","transcript_path":"/private/raw","model":{"name":"synthetic"}},self.n+dt)
 def test_missing_is_unobserved(self):self.assertEqual(self.view()["status"],"unobserved");self.assertIsNone(self.view()["quota"])
 def test_session_not_work(self):
  self.hook("SessionStart");self.assertEqual(self.view()["status"],"queued")
 def test_turn(self):
  self.hook("UserPromptSubmit");self.assertEqual(self.view()["status"],"running")
  self.hook("PermissionRequest",dt=2);self.assertEqual(self.view(2)["status"],"awaiting_approval")
  self.hook("PostToolUse",dt=4);self.assertEqual(self.view(4)["status"],"unknown")
  self.hook("PostToolBatch",dt=6);self.assertEqual(self.view(6)["status"],"running")
  self.hook("Stop",dt=8);v=self.view(8);self.assertEqual(v["status"],"completed");self.assertEqual(v["completionKind"],"execution");self.assertFalse(v["collaborationEnabled"])
 def test_parallel_tool_cannot_clear_approval_ambiguity(self):
  self.hook("UserPromptSubmit");self.hook("PermissionRequest",dt=2);self.hook("PostToolUse",dt=4);self.hook("PostToolUse",dt=6);self.hook("PreToolUse",dt=8);self.assertEqual(self.view(8)["status"],"unknown");self.hook("PostToolBatch",dt=10);self.assertEqual(self.view(10)["status"],"running")
 def test_duplicate_no_retrigger(self):
  self.hook("UserPromptSubmit");self.hook("Stop",dt=3);self.assertFalse(self.hook("Stop",dt=10));self.assertEqual(self.view(10)["timestamp"],self.n+3)
 def test_new_turn_retriggers(self):
  self.hook("Stop");self.hook("UserPromptSubmit",dt=5);self.hook("Stop",dt=10);self.assertEqual(self.view(10)["timestamp"],self.n+10)
 def test_late_tool_does_not_revive(self):
  self.hook("UserPromptSubmit");self.hook("Interrupt",dt=2);self.assertFalse(self.hook("PostToolUse",dt=4));self.assertEqual(self.view(4)["status"],"paused")
 def test_subagent_not_main_finish(self):
  self.hook("UserPromptSubmit");self.hook("SubagentStop",dt=2);self.assertEqual(self.view(2)["status"],"running")
 def test_concurrent(self):
  self.hook("UserPromptSubmit","A");self.hook("UserPromptSubmit","B",1);self.hook("PermissionRequest","A",2);self.hook("Stop","B",3);v=self.view(3);self.assertEqual(v["status"],"awaiting_approval");self.assertEqual(v["waitingCount"],1)
 def test_unknown_on_stale(self):
  self.hook("UserPromptSubmit");self.assertEqual(self.view(901)["status"],"unknown")
  self.hook("PermissionRequest",dt=902);self.assertEqual(self.view(1503)["status"],"unknown")
 def test_failure_classes(self):
  for i,(err,status) in enumerate([("rate_limit","rate_limited"),("authentication_failed","auth_required"),("server_error","failed")]):
   self.hook("StopFailure",dt=10*i,error=err,error_details="SECRET");self.assertEqual(self.view(10*i)["status"],status)
 def test_notification(self):
  self.hook("Notification",notification_type="permission_prompt");self.assertEqual(self.view()["status"],"awaiting_approval")
  self.hook("Notification",dt=2,notification_type="idle_prompt");self.assertEqual(self.view(2)["status"],"queued")
 def test_out_of_order(self):
  self.hook("Stop",dt=5);self.assertFalse(self.hook("UserPromptSubmit",dt=2));self.assertEqual(self.view(5)["status"],"completed")
 def test_privacy(self):
  self.hook("UserPromptSubmit",prompt="SECRET-PROMPT",cwd="/private/FILE",transcript_path="/secret/file")
  p=next((self.r/"events").glob("*.json"));v=json.loads(p.read_text());self.assertNotIn("SECRET",p.read_text());self.assertNotIn("/private",p.read_text());self.assertNotEqual(v["id"],"alpha")
 def test_quota_values_and_no_inference(self):
  self.quota({"five_hour":{"used_percentage":23.5,"resets_at":self.n+3600},"seven_day":{"used_percentage":41.2,"resets_at":self.n+7*86400},"spend_limit":{"used_percentage":9,"resets_at":self.n+100}})
  v=self.view()["quota"];self.assertEqual(v["fiveHour"]["remaining"],76);self.assertEqual(v["weekly"]["remaining"],58);self.assertFalse(v["weeklyOnly"])
 def test_missing_partial_not_full(self):
  self.quota({"seven_day":{"used_percentage":100,"resets_at":self.n+3600}})
  v=self.view()["quota"];self.assertEqual(v["weekly"]["remaining"],0);self.assertIsNone(v["fiveHour"]);self.assertFalse(v["weeklyOnly"])
  self.quota({},dt=2);self.assertIsNone(self.view(2)["quota"])
 def test_reset_and_stale(self):
  values={"five_hour":{"used_percentage":10,"resets_at":self.n+700},"seven_day":{"used_percentage":20,"resets_at":self.n+86400}}
  self.quota(values);self.quota(values,dt=650);self.assertTrue(self.view(650)["quota"]["stale"])
  self.assertIsNone(self.view(701)["quota"]["fiveHour"]);self.assertIsNotNone(self.view(701)["quota"]["weekly"])
  self.assertIsNone(self.view(1801)["quota"])
 def test_schema_invalid(self):
  self.quota({"five_hour":{"used_percentage":True,"resets_at":self.n+100},"seven_day":{"used_percentage":-1,"resets_at":self.n+100}})
  self.assertIsNone(self.view()["quota"])
 def test_newer_session_missing_not_mixed(self):
  self.quota({"five_hour":{"used_percentage":10,"resets_at":self.n+1000}},"A")
  self.quota({"seven_day":{"used_percentage":20,"resets_at":self.n+86400}},"B",2)
  v=self.view(2)["quota"];self.assertIsNone(v["fiveHour"]);self.assertEqual(v["weekly"]["remaining"],80)
 def test_symlink_ignored(self):
  self.hook("UserPromptSubmit");file=next((self.r/"events").glob("*.json"));other=self.r/"private-file";file.rename(other);file.symlink_to(other);self.assertEqual(self.view()["status"],"unobserved")
 def test_hook_stdout_empty_on_error(self):
  p=subprocess.run([sys.executable,c.__file__,"hook","--test-root",str(self.r)],input=b'not JSON',capture_output=True);self.assertEqual(p.returncode,0);self.assertEqual(p.stdout,b"");self.assertEqual(p.stderr,b"")
 def test_no_decisions_at_permission(self):
  p=subprocess.run([sys.executable,c.__file__,"hook","--test-root",str(self.r)],input=json.dumps({"session_id":"synthetic","hook_event_name":"PermissionRequest","tool_input":{"cmd":"bad"}}).encode(),capture_output=True);self.assertEqual(p.returncode,0);self.assertEqual(p.stdout,b"")
if __name__=="__main__":unittest.main(verbosity=2)
