package sample;
import java.lang.instrument.*;
import java.util.*;
import java.io.*;
import java.nio.file.*;
import java.security.*;
import java.util.concurrent.*;
public final class Sample {
 public static void premain(String opt,Instrumentation engine){
  Map<String,String> sources=new ConcurrentHashMap<>();
  engine.addTransformer(new ClassFileTransformer(){
   public byte[] transform(ClassLoader l,String n,Class<?> c,ProtectionDomain d,byte[] buf){
    try{
     if(n==null||d==null||d.getCodeSource()==null)return null;
     String path=d.getCodeSource().getLocation().getPath().replace('\\','/');
     if(path.contains("/mods/")||path.contains("/plugins/"))sources.put(n.replace('/','.'),new File(path).getName());
    }catch(Exception ignored){}
    return null;
   }
  });
  Thread worker=new Thread(()->{
   Map<String,Integer> hits=new HashMap<>();
   Thread main=null;
   for(int i=1;;i++){
    try {
     Thread.sleep(100);
     if(main==null||!main.isAlive()){
      for(Thread t:Thread.getAllStackTraces().keySet())if(t.getName().equals("Server thread"))main=t;
     }
     if(main!=null&&main.getState()==Thread.State.RUNNABLE)for(StackTraceElement frame:main.getStackTrace()){
      String file=sources.get(frame.getClassName());
      if(file!=null&&!file.isEmpty()){hits.merge(file,1,Integer::sum);break;}
     }
     if(i%100==0){
      List<String> rows=new ArrayList<>();
      hits.entrySet().stream().sorted((a,b)->b.getValue()-a.getValue()).limit(8).forEach(e->rows.add(e.getValue()+" / 100  "+e.getKey()));
      Files.write(Paths.get("landesk-samples.txt"),rows);hits.clear();
     }
    } catch(Exception ex){return;}
   }
  },"LanDesk profiler");
  worker.setDaemon(true);worker.start();
 }
}
