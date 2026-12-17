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
[assembly:AssemblyVersion("2.4.0.17")]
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
 bool opening,failed,parked;
 System.Threading.RegisteredWaitHandle registration;
 readonly Timer idle=new Timer{Interval=4000};
 readonly string signalName;
 readonly System.Threading.EventWaitHandle wake;

 readonly Label label=new Label();
 readonly Image splashIcon;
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
   Application.Run(new Desktop(signal,@"Local\McLanServer-"+key));
  }
 }
 Desktop(System.Threading.EventWaitHandle signal,string name){
  signalName=name;
  wake=signal;
  Icon=System.Drawing.Icon.ExtractAssociatedIcon(Application.ExecutablePath);
  Text="Mc lan server";Width=1300;Height=865;
  StartPosition=FormStartPosition.CenterScreen;MinimumSize=new Size(780,580);
  BackColor=Color.FromArgb(14,18,22);ForeColor=Color.White;
  label.Dock=DockStyle.Fill;label.TextAlign=ContentAlignment.MiddleCenter;
  label.Font=new Font("Segoe UI",14,FontStyle.Bold);
  label.ForeColor=Color.FromArgb(171,237,147);
  label.Text="Loading your servers...";
  try{splashIcon=Image.FromFile(Path.Combine(folder,"app-icon.png"));}catch(Exception){}
  label.Paint+=(s,e)=>{
   var g=e.Graphics;
   using(var shade=new System.Drawing.Drawing2D.LinearGradientBrush(label.ClientRectangle,Color.FromArgb(10,22,24),Color.FromArgb(23,32,45),95f))g.FillRectangle(shade,label.ClientRectangle);
   int cx=label.Width/2,cy=label.Height/2;
   if(splashIcon!=null){g.InterpolationMode=System.Drawing.Drawing2D.InterpolationMode.NearestNeighbor;g.DrawImage(splashIcon,new Rectangle(cx-62,cy-134,124,124));}
   using(var heading=new Font("Segoe UI",23,FontStyle.Bold))
   using(var ink=new SolidBrush(Color.FromArgb(234,247,239)))
   using(var format=new StringFormat{Alignment=StringAlignment.Center})g.DrawString("McLanServer",heading,ink,new RectangleF(0,cy+6,label.Width,48),format);
   using(var detail=new Font("Segoe UI",11))
   using(var ink=new SolidBrush(Color.FromArgb(165,184,184)))
   using(var format=new StringFormat{Alignment=StringAlignment.Center})g.DrawString(label.Text,detail,ink,new RectangleF(20,cy+60,label.Width-40,100),format);
  };
  Controls.Add(label);
  HandleCreated+=(s,e)=>Tint("#0e1216");
  Shown+=(s,e)=>{
   registration=System.Threading.ThreadPool.RegisterWaitForSingleObject(wake,(state,timeout)=>Ui(ActivateWindow),null,System.Threading.Timeout.Infinite,false);
   StartBackend();
  };
  SizeChanged+=(s,e)=>UpdateVisibility();
  idle.Tick+=(s,e)=>{idle.Stop();SuspendView();};
  label.Click+=(s,e)=>{if(failed)Open();};
  FormClosing+=ClosingWindow;
  FormClosed+=(s,e)=>{
   done=true;
   if(registration!=null)registration.Unregister(null);
   idle.Dispose();backend.Dispose();
   if(splashIcon!=null)splashIcon.Dispose();
  };
 }
 void ActivateWindow(){
  if(done||IsDisposed)return;
  if(WindowState==FormWindowState.Minimized)WindowState=FormWindowState.Normal;
  Show();Activate();
  if(failed||web==null)Open();
  else if(!opening)web.Focus();
 }
 void UpdateVisibility(){
  if(done||IsDisposed)return;
  if(WindowState==FormWindowState.Minimized){
   if(!parked){parked=true;idle.Start();}
   return;
  }
  if(!parked)return;
  idle.Stop();parked=false;
  if(web==null){if(!failed)Open();return;}
  if(opening||failed)return;
  ResumeView(web);
 }
 void ResumeView(WebView2 active){
  if(done||active!=web||IsDisposed)return;
  try{
   var core=active.CoreWebView2;
   active.Visible=true;
   try{core.Resume();}catch(NotImplementedException){}
   try{core.MemoryUsageTargetLevel=CoreWebView2MemoryUsageTargetLevel.Normal;}catch(Exception){}
  }catch(Exception){Recover(active);}
 }
 async void SuspendView(){
  var active=web;
  if(done||!parked||opening||failed||active==null)return;
  try{
   var core=active.CoreWebView2;
   active.Visible=false;
   try{core.MemoryUsageTargetLevel=CoreWebView2MemoryUsageTargetLevel.Low;}catch(Exception){}
   await core.TrySuspendAsync();
  }catch(Exception){} // Older runtimes can still throttle a hidden controller.
  if(!parked&&active==web&&!failed)ResumeView(active);
 }
 void Ui(Action a){
  try{if(!IsDisposed&&IsHandleCreated)BeginInvoke(a);}catch(InvalidOperationException){}
 }
 void Recover(WebView2 broken){
  if(done||IsDisposed||broken!=web||failed)return;
  failed=true;
  label.Text="WebView2 stopped. Click here or reopen McLanServer.exe to reconnect.";
  label.Visible=true;label.BringToFront();
  // A process exit is not a request to create another browser.
  if(!opening)ReleaseView();
 }
 void ReleaseView(){
  var old=web;web=null;
  if(old!=null){Controls.Remove(old);try{old.Dispose();}catch(Exception){}}
 }
 void Navigate(){
  if(done||web==null||entry==null||failed||IsDisposed)return;
  try{
   if(web.CoreWebView2==null){Recover(web);return;}
   web.CoreWebView2.Navigate(entry);label.Visible=false;web.Focus();
  }catch(Exception){Recover(web);}
 }
 async void Open(){
  if(opening||done||IsDisposed||entry==null||parked)return;
  opening=true;failed=false;
  label.Text="Opening dashboard...";
  label.Visible=true;label.BringToFront();
  ReleaseView();
  var current=new WebView2();
  web=current;
  try{
   current.DefaultBackgroundColor=BackColor;current.Dock=DockStyle.Fill;
   Controls.Add(current);label.BringToFront();
   var data=Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),"McLanServer","WebView");
   var env=await CoreWebView2Environment.CreateAsync(null,data);
   if(done||IsDisposed)return;
   await current.EnsureCoreWebView2Async(env);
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
  }catch(Exception ex){
   if(done||IsDisposed)return;
   failed=true;
   label.Text="Check WebView2 Runtime. Click to retry.\n"+ex.Message;
  }finally{
   opening=false;
   if(!done&&!IsDisposed){
    if(failed)ReleaseView();
    else {Navigate();if(parked)idle.Start();}
   }
  }
 }
 void StartBackend(){
  try{
   var shell=Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles),"PowerShell","7","pwsh.exe");
   if(!File.Exists(shell))shell=Path.Combine(Environment.SystemDirectory,"WindowsPowerShell","v1.0","powershell.exe");
   backend.StartInfo=new ProcessStartInfo(shell,"-NoLogo -NoProfile -ExecutionPolicy Bypass -File \""+Path.Combine(folder,"Dashboard.ps1")+"\" -NoBrowser -DesktopHost"){
    UseShellExecute=false,CreateNoWindow=true,WorkingDirectory=folder,RedirectStandardError=true,RedirectStandardOutput=true
   };
   backend.StartInfo.EnvironmentVariables["MCLAN_DESKTOP_SIGNAL"]=signalName;
   backend.OutputDataReceived+=(s,e)=>{
    if(e.Data==null||entry!=null)return;
    var m=Regex.Match(e.Data,@"^(http://127\.0\.0\.1:[0-9]+/)#[a-f0-9]{64}$");
    if(m.Success){
     Ui(()=>{if(entry==null){entry=m.Value;origin=m.Groups[1].Value;Open();}});
    }
   };
   backend.ErrorDataReceived+=(s,e)=>{if(e.Data!=null&&problem.Length<800)problem+=e.Data+"\n";};
   backend.EnableRaisingEvents=true;
   backend.Exited+=(s,e)=>Ui(()=>{
    done=true;
    if(IsDisposed)return;
    if(backend.ExitCode!=0)MessageBox.Show("Launcher stopped.\n"+problem,"McLanServer");
    Close();
   });
   started=backend.Start();backend.BeginOutputReadLine();backend.BeginErrorReadLine();
  }catch(Exception ex){
   done=true;MessageBox.Show(ex.Message,"McLanServer");Close();
  }
 }
 async void ClosingWindow(object sender,FormClosingEventArgs e){
  if(done||!started)return;
  e.Cancel=true;
  if(entry==null||failed||opening||web==null||parked){e.Cancel=false;return;}
  var active=web;
  try{
   string busy=await web.ExecuteScriptAsync("typeof state==='object' && !state.task.busy ? 'idle' : 'busy'");
   if(done||active!=web)return;
   if(busy=="\"idle\"")await web.ExecuteScriptAsync("api('quit');void 0");
   else MessageBox.Show("Finish the task or stop the server before closing.","McLanServer");
  }catch(Exception){Recover(active);}
 }
}
