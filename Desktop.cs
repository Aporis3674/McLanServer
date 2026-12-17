using System;
using System.IO;
using System.Diagnostics;
using System.Drawing;
using System.Windows.Forms;
using Microsoft.Web.WebView2.WinForms;
using Microsoft.Web.WebView2.Core;
using System.Text.RegularExpressions;
using System.Reflection;
[assembly:AssemblyTitle("McLanServer Desktop")]
[assembly:AssemblyVersion("2.4.0.14")]
sealed class Desktop:Form {
 [System.Runtime.InteropServices.DllImport("dwmapi.dll")]
 static extern int DwmSetWindowAttribute(IntPtr hwnd,int attr,ref int value,int size);
 void Tint(string hex){
  try{
   if(!Regex.IsMatch(hex,"^#[0-9a-fA-F]{6}$"))return;
   int dark=1,bg=System.Drawing.ColorTranslator.ToWin32(System.Drawing.ColorTranslator.FromHtml(hex)),fg=0xf5f2ef;
   if(DwmSetWindowAttribute(Handle,20,ref dark,4)!=0)DwmSetWindowAttribute(Handle,19,ref dark,4);
   DwmSetWindowAttribute(Handle,35,ref bg,4);
   DwmSetWindowAttribute(Handle,36,ref fg,4);
  }catch(Exception){}
 }
 WebView2 web;
 bool opening,scheduled,failed;
 int failures;
 DateTime lastFailure;
 readonly Timer pulse=new Timer{Interval=300};
 readonly System.Threading.EventWaitHandle wake;

 readonly Label label=new Label();
 readonly Process backend=new Process();
 readonly string folder=AppDomain.CurrentDomain.BaseDirectory;
 string origin,entry,problem="";
 bool started,done;
 [STAThread] static void Main(){
  Application.EnableVisualStyles();
  Application.SetCompatibleTextRenderingDefault(false);
  string key;
  using(var sha=System.Security.Cryptography.SHA256.Create())
   key=BitConverter.ToString(sha.ComputeHash(System.Text.Encoding.UTF8.GetBytes(Application.ExecutablePath.ToUpperInvariant()+Environment.UserName)));
  bool first;
  using(var signal=new System.Threading.EventWaitHandle(false,System.Threading.EventResetMode.AutoReset,@"Local\McLanServer-"+key,out first)){
   if(!first){signal.Set();return;}
   Application.Run(new Desktop(signal));
  }
 }
 Desktop(System.Threading.EventWaitHandle signal){
  wake=signal;
  Icon=System.Drawing.Icon.ExtractAssociatedIcon(Application.ExecutablePath);
  Text="McLanServer   ·   Desktop   /   RC14";Width=1300;Height=865;
  StartPosition=FormStartPosition.CenterScreen;MinimumSize=new Size(780,580);
  BackColor=Color.FromArgb(14,18,22);ForeColor=Color.White;
  label.Dock=DockStyle.Fill;label.TextAlign=ContentAlignment.MiddleCenter;
  label.Font=new Font("Segoe UI",14,FontStyle.Bold);
  label.ForeColor=Color.FromArgb(171,237,147);
  label.Text="McLanServer    /    Java Edition";
  label.Paint+=(s,e)=>{if(Icon!=null)e.Graphics.DrawIcon(Icon,new Rectangle((label.Width-48)/2,label.Height/2-82,48,48));};
  Controls.Add(label);
  HandleCreated+=(s,e)=>Tint("#0e1216");
  Shown+=(s,e)=>{pulse.Start();Open();};
  pulse.Tick+=(s,e)=>{
   if(!wake.WaitOne(0)||done)return;
   if(WindowState==FormWindowState.Minimized)WindowState=FormWindowState.Normal;
   Show();Activate();
   failures=0;
   if(!opening&&!scheduled)CheckWindow();
  };
  label.Click+=(s,e)=>{if(!opening&&!scheduled){failures=0;Open();}};
  FormClosing+=ClosingWindow;
  FormClosed+=(s,e)=>pulse.Dispose();
 }
 async void CheckWindow(){
  if(failed||web==null){Open();return;}
  if(entry==null)return;
  var active=web;
  try{
   var check=active.ExecuteScriptAsync("document.readyState");
   if(await System.Threading.Tasks.Task.WhenAny(check,System.Threading.Tasks.Task.Delay(1500))==check &&
      await check!="null"){if(active==web&&!done)active.Focus();return;}
  }catch(Exception){}
  if(!done&&!IsDisposed&&!scheduled&&active==web)Open();
 }
 void Ui(Action a){
  try{if(!IsDisposed&&IsHandleCreated)BeginInvoke(a);}catch(InvalidOperationException){}
 }
 void Recover(WebView2 broken){
  if(done||IsDisposed||broken!=web||scheduled)return;
  failed=true;
  label.Visible=true;label.BringToFront();
  if(opening)return;
  if((DateTime.UtcNow-lastFailure).TotalSeconds>30)failures=0;
  lastFailure=DateTime.UtcNow;
  if(++failures>3){
   label.Text="WebView2 unavailable. Click to retry or reopen McLanServer.exe.";
   return;
  }
  scheduled=true;
  label.Text="Reconnecting to McLanServer...";
  var retry=new Timer{Interval=700*failures};
  retry.Tick+=(s,e)=>{retry.Dispose();scheduled=false;if(!done&&!IsDisposed)Open();};
  retry.Start();
 }
 void Navigate(){
  if(done||web==null||entry==null||failed||IsDisposed)return;
  try{
   if(web.CoreWebView2==null){Recover(web);return;}
   web.CoreWebView2.Navigate(entry);label.Visible=false;web.Focus();
  }catch(Exception){Recover(web);}
 }
 async void Open(){
  if(opening||done||IsDisposed)return;
  opening=true;failed=false;
  label.Text="McLanServer    /    Java Edition";
  label.Visible=true;label.BringToFront();
  bool initialized=false;
  var previous=web;
  var current=new WebView2();
  web=current;
  try{
   if(previous!=null){Controls.Remove(previous);try{previous.Dispose();}catch(Exception){}}
   current.DefaultBackgroundColor=BackColor;current.Dock=DockStyle.Fill;
   Controls.Add(current);label.BringToFront();
   var data=Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),"McLanServer","WebView");
   var env=await CoreWebView2Environment.CreateAsync(null,data);
   await web.EnsureCoreWebView2Async(env);
   if(IsDisposed)return;
   web.CoreWebView2.WebMessageReceived+=(s,e)=>{if(origin!=null&&e.Source.StartsWith(origin,StringComparison.Ordinal)){try{Tint(e.TryGetWebMessageAsString());}catch(Exception){}}};
   web.CoreWebView2.Settings.AreDevToolsEnabled=false;
   web.CoreWebView2.Settings.AreDefaultContextMenusEnabled=false;
   web.CoreWebView2.NavigationStarting+=(s,e)=>{
    if(origin==null||!e.Uri.StartsWith(origin,StringComparison.Ordinal))e.Cancel=true;
   };
   web.CoreWebView2.NewWindowRequested+=(s,e)=>{
    e.Handled=true;
    Uri link;
    if(e.IsUserInitiated&&Uri.TryCreate(e.Uri,UriKind.Absolute,out link)&&link.Scheme=="https")
     Process.Start(new ProcessStartInfo(link.AbsoluteUri){UseShellExecute=true});
   };
   current.CoreWebView2.ProcessFailed+=(s,e)=>{
    var kind=e.ProcessFailedKind;
    if(kind==CoreWebView2ProcessFailedKind.BrowserProcessExited||kind==CoreWebView2ProcessFailedKind.RenderProcessExited)
     Ui(()=>Recover(current));
   };
   initialized=true;
   if(started)return;
   var shell=Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles),"PowerShell","7","pwsh.exe");
   if(!File.Exists(shell))shell=Path.Combine(Environment.SystemDirectory,"WindowsPowerShell","v1.0","powershell.exe");
   backend.StartInfo=new ProcessStartInfo(shell,"-NoLogo -NoProfile -ExecutionPolicy Bypass -File \""+Path.Combine(folder,"Dashboard.ps1")+"\" -NoBrowser -DesktopHost"){
    UseShellExecute=false,CreateNoWindow=true,WorkingDirectory=folder,RedirectStandardError=true,RedirectStandardOutput=true
   };
   backend.OutputDataReceived+=(s,e)=>{
    if(e.Data==null||entry!=null)return;
    var m=Regex.Match(e.Data,@"^(http://127\.0\.0\.1:[0-9]+/)#[a-f0-9]{64}$");
    if(m.Success){
     entry=m.Value;origin=m.Groups[1].Value;
     Ui(()=>{if(!opening)Navigate();});
    }
   };
   backend.ErrorDataReceived+=(s,e)=>{if(e.Data!=null&&problem.Length<800)problem+=e.Data+"\n";};
   backend.EnableRaisingEvents=true;
   backend.Exited+=(s,e)=>Ui(()=>{
    done=true;
    if(backend.ExitCode!=0)MessageBox.Show("Launcher stopped.\n"+problem,"McLanServer");
    Close();
   });
   started=backend.Start();backend.BeginOutputReadLine();backend.BeginErrorReadLine();
  }catch(Exception ex){
   if(done||IsDisposed)return;
   if(started||!initialized){
    failed=true;
    if(failures>=3)label.Text="Check WebView2 Runtime. Click to retry.\n"+ex.Message;
   }else{
    MessageBox.Show(ex.Message,"McLanServer");Close();
   }
  }finally{
   opening=false;
   if(!done&&!IsDisposed){
    if(failed)Recover(current);
    else if(entry!=null)Navigate();
   }
  }
 }
 async void ClosingWindow(object sender,FormClosingEventArgs e){
  if(done||!started)return;
  e.Cancel=true;
  if(entry==null||failed||opening){e.Cancel=false;return;}
  var active=web;
  try{
   string busy=await web.ExecuteScriptAsync("typeof state==='object' && !state.task.busy ? 'idle' : 'busy'");
   if(done||active!=web)return;
   if(busy=="\"idle\"")await web.ExecuteScriptAsync("api('quit');void 0");
   else MessageBox.Show("Finish the task or stop the server before closing.","McLanServer");
  }catch(Exception){Recover(active);}
 }
}
