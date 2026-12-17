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
[assembly:AssemblyVersion("2.4.0.13")]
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
 readonly WebView2 web=new WebView2();
 readonly Label label=new Label();
 readonly Process backend=new Process();
 readonly string folder=AppDomain.CurrentDomain.BaseDirectory;
 string origin,entry,problem="";
 bool started,done;
 [STAThread] static void Main(){
  Application.EnableVisualStyles();
  Application.SetCompatibleTextRenderingDefault(false);
  Application.Run(new Desktop());
 }
 Desktop(){
  Icon=System.Drawing.Icon.ExtractAssociatedIcon(Application.ExecutablePath);
  Text="McLanServer   ·   Desktop   /   RC13";Width=1300;Height=865;
  StartPosition=FormStartPosition.CenterScreen;MinimumSize=new Size(780,580);
  BackColor=Color.FromArgb(14,18,22);ForeColor=Color.White;
  label.Dock=DockStyle.Fill;label.TextAlign=ContentAlignment.MiddleCenter;
  label.Font=new Font("Segoe UI",14,FontStyle.Bold);
  label.ForeColor=Color.FromArgb(171,237,147);
  label.Text="McLanServer    /    Java Edition";
  label.Paint+=(s,e)=>{if(Icon!=null)e.Graphics.DrawIcon(Icon,new Rectangle((label.Width-48)/2,label.Height/2-82,48,48));};
  web.DefaultBackgroundColor=BackColor;web.Dock=DockStyle.Fill;
  Controls.Add(web);Controls.Add(label);label.BringToFront();
  HandleCreated+=(s,e)=>Tint("#0e1216");
  Shown+=Open;FormClosing+=ClosingWindow;
 }
 void Ui(Action a){if(!IsDisposed&&IsHandleCreated)BeginInvoke(a);}
 async void Open(object sender,EventArgs args){
  try{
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
   web.CoreWebView2.ProcessFailed+=(s,e)=>{if(entry!=null)Ui(()=>web.CoreWebView2.Navigate(entry));};
   var shell=Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles),"PowerShell","7","pwsh.exe");
   if(!File.Exists(shell))shell=Path.Combine(Environment.SystemDirectory,"WindowsPowerShell","v1.0","powershell.exe");
   backend.StartInfo=new ProcessStartInfo(shell,"-NoLogo -NoProfile -ExecutionPolicy Bypass -File \""+Path.Combine(folder,"Dashboard.ps1")+"\" -NoBrowser"){
    UseShellExecute=false,CreateNoWindow=true,WorkingDirectory=folder,RedirectStandardError=true,RedirectStandardOutput=true
   };
   backend.OutputDataReceived+=(s,e)=>{
    if(e.Data==null||entry!=null)return;
    var m=Regex.Match(e.Data,@"^(http://127\.0\.0\.1:[0-9]+/)#[a-f0-9]{64}$");
    if(m.Success){
     entry=m.Value;origin=m.Groups[1].Value;
     Ui(()=>{web.CoreWebView2.Navigate(entry);label.Visible=false;web.Focus();});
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
   MessageBox.Show("Check WebView2 Runtime, .NET Framework 4.8 and the extracted files.\n"+ex.Message,"McLanServer");
   if(!started)Close();
  }
 }
 async void ClosingWindow(object sender,FormClosingEventArgs e){
  if(done||!started)return;
  e.Cancel=true;
  if(entry==null)return;
  try{
   string busy=await web.ExecuteScriptAsync("typeof state==='object' && !state.task.busy ? 'idle' : 'busy'");
   if(done)return;
   if(busy=="\"idle\"")await web.ExecuteScriptAsync("api('quit');void 0");
   else MessageBox.Show("Finish the task or stop the server before closing.","McLanServer");
  }catch(Exception){if(!done)web.CoreWebView2.Navigate(entry);}
 }
}
