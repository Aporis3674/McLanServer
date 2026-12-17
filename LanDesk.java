package lan;
import java.util.*;
import java.nio.file.*;
import java.nio.charset.StandardCharsets;
import org.bukkit.*;
import org.bukkit.command.*;
import org.bukkit.entity.*;
import org.bukkit.inventory.*;
import org.bukkit.event.*;
import org.bukkit.event.entity.*;
import org.bukkit.event.player.*;
import org.bukkit.plugin.java.JavaPlugin;
import com.google.gson.Gson;
public final class LanDesk extends JavaPlugin implements Listener {
 private UUID focus;
 private final Gson gson=new Gson();
 private int total,done,radius,cx,cz,generation;
 private World zone;
 private boolean pending;
 private String status="Ready";
 private long sampled;
 private int entities,mobs,loaded;
 private int[] terrain;
 private double[] center;
 private final Map<String,Map<String,String>> policies=new HashMap<>();
 private String view="";
 private boolean paused;
 private List<int[]> density=new ArrayList<>();
 private String opt(World w,String k){return policies.getOrDefault(w.getName(),Collections.emptyMap()).getOrDefault(k,"");}
 private boolean off(World w,String k){return opt(w,k).equals("false");}
 private int val(World w,String k,int fallback){try{return Integer.parseInt(opt(w,k));}catch(Exception e){return fallback;}}
 private void loadWorlds(){
  Path root=Paths.get("world-manager");
  if(!Files.isDirectory(root)||Files.isSymbolicLink(root))return;
  try(DirectoryStream<Path> files=Files.newDirectoryStream(root,"*.json")){
   for(Path f:files)try{
    if(Files.isSymbolicLink(f))continue;
    String name=f.getFileName().toString().replaceFirst("[.]json$","");
    if(!name.matches("[a-zA-Z0-9_-]{1,48}"))continue;
    Map<String,String> m=gson.fromJson(Files.readString(f).replace("\uFEFF",""),new com.google.gson.reflect.TypeToken<Map<String,String>>(){}.getType());
    policies.put(name,m);
    World w=Bukkit.getWorld(name);
    if(w==null&&name.startsWith("wm_")&&"true".equals(m.get("extra"))&&!Files.isSymbolicLink(Bukkit.getWorldContainer().toPath().resolve(name)))w=Bukkit.createWorld(new WorldCreator(name));
    if(w==null)continue;
    if(m.containsKey("difficulty"))w.setDifficulty(Difficulty.valueOf(m.get("difficulty").toUpperCase(Locale.ROOT)));
    if(m.containsKey("day"))w.setFullTime(24000L*val(w,"day",0)+w.getTime());
    if(m.containsKey("time")){w.setTime(val(w,"time",0));w.setGameRule(GameRule.DO_DAYLIGHT_CYCLE,false);}
    if(m.containsKey("weather")){
     String a=m.get("weather");w.setGameRule(GameRule.DO_WEATHER_CYCLE,a.equals("cycle"));
     if(!a.equals("cycle")){w.setStorm(!a.equals("clear"));w.setThundering(a.equals("thunder"));}
    }
    if(m.containsKey("growth"))w.setGameRule(GameRule.RANDOM_TICK_SPEED,val(w,"growth",3));
    if(m.containsKey("raids"))w.setGameRule(GameRule.DISABLE_RAIDS,off(w,"raids"));
    if(m.containsKey("spawn")){String[] a=m.get("spawn").split(" ");w.setSpawnLocation(Integer.parseInt(a[0]),Integer.parseInt(a[1]),Integer.parseInt(a[2]));}
    if(m.containsKey("border")){String[] a=m.get("border").split(" ");w.getWorldBorder().setCenter(Integer.parseInt(a[0]),Integer.parseInt(a[1]));w.getWorldBorder().setSize(Integer.parseInt(a[2]));}
    for(String k:m.keySet())if(k.startsWith("rule_")&&!w.setGameRuleValue(k.substring(5),m.get(k)))getLogger().warning("Unknown rule "+k);
   }catch(Exception e){getLogger().warning(f+" "+e);}
  }catch(Exception e){getLogger().warning(e.toString());}
 }
 private boolean permitted(Player p,World w){
  String ids=opt(w,"allowlist");
  return ids.isEmpty()||w==Bukkit.getWorlds().get(0)||Arrays.asList(ids.split(",")).contains(p.getUniqueId().toString());
 }
 @EventHandler(ignoreCancelled=true) public void travel(PlayerTeleportEvent e){
  if(e.getTo()!=null&&!permitted(e.getPlayer(),e.getTo().getWorld()))e.setCancelled(true);
 }
 private String group(World w){return "true".equals(opt(w,"separateInventory"))?w.getUID().toString():"shared";}
 private void enter(Player p,World from){
  World w=p.getWorld();
  try{
   if(from!=null&&!group(from).equals(group(w))){
    p.closeInventory();
    Path folder=getDataFolder().toPath().resolve("items").resolve(p.getUniqueId().toString());Files.createDirectories(folder);
    Path target=folder.resolve(group(w)+".yml"),prior=folder.resolve(group(from)+".yml");
    var saved=new org.bukkit.configuration.file.YamlConfiguration();
    var next=new org.bukkit.configuration.file.YamlConfiguration();
    if(Files.exists(target))next.load(target.toFile());
    for(int j=0;j<p.getInventory().getSize();j++)saved.set("slot"+j,p.getInventory().getItem(j));
    Path temp=Files.createTempFile(folder,"items",".tmp");saved.save(temp.toFile());
    Files.move(temp,prior,StandardCopyOption.REPLACE_EXISTING);
    for(int j=0;j<p.getInventory().getSize();j++)p.getInventory().setItem(j,next.getItemStack("slot"+j));
    p.saveData();
   }
   String mode=opt(w,"mode");
   if(!mode.isEmpty())p.setGameMode(GameMode.valueOf(mode.toUpperCase(Locale.ROOT)));
   else if(from!=null&&!opt(from,"mode").isEmpty())p.setGameMode(Bukkit.getDefaultGameMode());
  }catch(Exception e){getLogger().severe("World transition failed: "+e);p.kickPlayer("World data error. Contact owner.");return;}
  if(!permitted(p,w))p.teleport(Bukkit.getWorlds().get(0).getSpawnLocation());
 }
 @EventHandler public void changed(PlayerChangedWorldEvent e){enter(e.getPlayer(),e.getFrom());}
 @EventHandler(ignoreCancelled=true) public void spawn(CreatureSpawnEvent e){
  World w=e.getLocation().getWorld();if(!policies.containsKey(w.getName()))return;
  LivingEntity a=e.getEntity();
  if((a instanceof Phantom&&off(w,"phantom"))||Arrays.asList(opt(w,"blocked").toUpperCase(Locale.ROOT).split(",")).contains(a.getType().name())||Math.random()*100>=val(w,"spawnPercent",100)){e.setCancelled(true);return;}
  int limit=val(w,"chunkLimit",-1);
  if(limit>=0&&e.getLocation().getChunk().getEntities().length>=limit){e.setCancelled(true);return;}
  Class<? extends LivingEntity> t=a instanceof Monster?Monster.class:a instanceof Animals?Animals.class:a instanceof Villager?Villager.class:null;
  int max=val(w,t==Monster.class?"monsters":t==Animals.class?"animals":"villagers",-1);
  if(t!=null&&max>=0&&w.getEntitiesByClass(t).size()>=max)e.setCancelled(true);
 }
 @EventHandler public void blast(ExplosionPrimeEvent e){
  World w=e.getEntity().getWorld();
  if((e.getEntity() instanceof Creeper&&off(w,"creeperDamage"))||(e.getEntity() instanceof TNTPrimed&&off(w,"tnt")))e.setCancelled(true);
 }
 @EventHandler public void grief(EntityChangeBlockEvent e){if(e.getEntity() instanceof Enderman&&off(e.getEntity().getWorld(),"endermanGrief"))e.setCancelled(true);}
 @EventHandler public void hunger(FoodLevelChangeEvent e){if(e.getEntity() instanceof Player p&&off(p.getWorld(),"hunger")&&e.getFoodLevel()<p.getFoodLevel())e.setCancelled(true);}
 @EventHandler public void damage(EntityDamageEvent e){if(e.getCause()==EntityDamageEvent.DamageCause.VOID&&off(e.getEntity().getWorld(),"voidDamage"))e.setCancelled(true);}
 public void onEnable(){
  Bukkit.getScheduler().runTask(this,this::loadWorlds);
  getServer().getPluginManager().registerEvents(this,this);
  Bukkit.getScheduler().runTaskTimer(this,this::snapshot,20L,40L);
  Bukkit.getScheduler().runTaskTimer(this,this::generate,20L,3L);
 }
 @EventHandler public void joined(PlayerJoinEvent e){
  enter(e.getPlayer(),null);

  try{
   Path dir=getDataFolder().toPath().resolve("seen");Files.createDirectories(dir);
   Files.writeString(dir.resolve(e.getPlayer().getUniqueId()+".txt"),java.time.Instant.now().toString());
  }catch(Exception err){getLogger().warning(err.toString());}
 }
 @EventHandler public void login(PlayerLoginEvent e){
  String key="until."+e.getPlayer().getUniqueId();
  long until=getConfig().getLong(key);
  if(until>System.currentTimeMillis())e.disallow(PlayerLoginEvent.Result.KICK_BANNED,"Access paused until "+java.time.Instant.ofEpochMilli(until)+" UTC. "+getConfig().getString("reason."+e.getPlayer().getUniqueId(),""));
 }
 private List<Object> slots(Inventory inv){
  List<Object> list=new ArrayList<>();
  for(int i=0;i<inv.getSize();i++){
   ItemStack it=inv.getItem(i);
   if(it!=null&&!it.getType().isAir())list.add(List.of(i,it.getType().getKey().toString(),it.getAmount()));
  }
  return list;
 }
 private void map(World w, Location point){
  terrain=new int[32*32];center=new double[]{point.getBlockX(),point.getBlockZ()};
  for(int i=0;i<terrain.length;i++){
   int x=(int)center[0]+(i%32-16)*4,z=(int)center[1]+(i/32-16)*4;
   if(!w.isChunkLoaded(x>>4,z>>4))continue;
   org.bukkit.block.Block b=w.getHighestBlockAt(x,z);
   String name=b.getType().name();
   terrain[i]=name.contains("WATER")?0x4985cc:name.contains("SAND")?0xeed494:name.contains("SNOW")?0xeeeeff:name.contains("LAVA")?0xfb7639:name.contains("STONE")?0x827d95:name.contains("LEAVES")?0x367046:0x79a758;
  }
 }
 private void snapshot(){
  try{
   Map<String,Object> d=new LinkedHashMap<>();
   d.put("at",System.currentTimeMillis());d.put("tps",Bukkit.getTPS()[0]);d.put("mspt",Bukkit.getAverageTickTime());
   Player p=focus==null?null:Bukkit.getPlayer(focus);
   World w=p==null?Bukkit.getWorlds().get(0):p.getWorld();
   if(!view.isEmpty()&&Bukkit.getWorld(view)!=null)w=Bukkit.getWorld(view);
   d.put("worlds",Bukkit.getWorlds().stream().map(World::getName).toList());
   WorldBorder b=w.getWorldBorder();d.put("border",new double[]{b.getCenter().getX(),b.getCenter().getZ(),b.getSize()});
   if(System.currentTimeMillis()-sampled>=9000){
    entities=0;mobs=0;loaded=0;
    for(World a:Bukkit.getWorlds()){
     loaded+=a.getLoadedChunks().length;
     for(Entity e:a.getEntities()){entities++;if(e instanceof Mob)mobs++;}
    }
    density.clear();
    Map<Chunk,Integer> counts=new HashMap<>();for(Entity ent:w.getEntities())counts.merge(ent.getChunk(),1,Integer::sum);for(Chunk ch:w.getLoadedChunks())density.add(new int[]{ch.getX(),ch.getZ(),counts.getOrDefault(ch,0)});
    density.sort((a1,a2)->Integer.compare(a2[2],a1[2]));
    map(w,p==null||p.getWorld()!=w?w.getSpawnLocation():p.getLocation());
    sampled=System.currentTimeMillis();
   }
   d.put("density",density);d.put("entities",entities);d.put("mobs",mobs);d.put("chunks",loaded);
   d.put("world",w.getName());d.put("seed",String.valueOf(w.getSeed()));d.put("terrain",terrain);d.put("center",center);
   d.put("progress",total>0?done+" / "+total:"Idle");d.put("status",status);
   List<Object> players=new ArrayList<>();
   for(Player a:Bukkit.getOnlinePlayers()){
    Location l=a.getLocation();
    Location death=a.getLastDeathLocation();
    if(death!=null&&death.getWorld()==w)d.put("death_"+a.getName(),new int[]{death.getBlockX(),death.getBlockZ()});
    players.add(List.of(a.getName(),a.getPing(),a.getStatistic(Statistic.PLAY_ONE_MINUTE)/20,a.getUniqueId().toString(),a.getWorld().getName(),l.getBlockX(),l.getBlockZ()));
   }
   d.put("players",players);
   if(p!=null){
    d.put("name",p.getName());d.put("hp",p.getHealth());d.put("food",p.getFoodLevel());d.put("xp",p.getLevel());
    d.put("inventory",slots(p.getInventory()));d.put("ender",slots(p.getEnderChest()));
   }
   Path dir=getDataFolder().toPath();Files.createDirectories(dir);
   Path tmp=dir.resolve("panel.tmp");
   Files.writeString(tmp,gson.toJson(d),StandardCharsets.UTF_8);
   Files.move(tmp,dir.resolve("panel.json"),StandardCopyOption.REPLACE_EXISTING);
  }catch(Exception e){getLogger().warning(e.toString());}
 }
 private void generate(){
  if(paused||pending||zone==null||done>=total)return;
  int width=radius*2+1,serial=generation;
  pending=true;
  zone.getChunkAtAsync(cx-radius+done%width,cz-radius+done/width,true).whenComplete((c,ex)->Bukkit.getScheduler().runTask(this,()->{
   if(serial!=generation)return;
   pending=false;
   if(ex!=null||c==null){status="Chunk generation failed";zone=null;return;}
   done++;if(done==total)status="Generation complete";
  }));
 }
 private int number(String text,int low,int high){
  int value=Integer.parseInt(text);if(value<low||value>high)throw new IllegalArgumentException("Out of range");return value;
 }
 public boolean onCommand(CommandSender sender,Command cmd,String label,String[] args){
  if(sender!=Bukkit.getConsoleSender())return true;
  try{
   String op=args[0];
   if(op.equals("hold")||op.equals("continue")){paused=op.equals("hold");status=paused?"Paused":"Running";return true;}
   if(op.equals("map")){view=args[1].equals("auto")?"":args[1];sampled=0;return true;}
   if(op.equals("warp")||op.equals("setspawn")){
    World target=Objects.requireNonNull(Bukkit.getWorld(args[1]));
    Location loc=target.getSpawnLocation();
    if(args.length>=5){
     int x=number(args[3],-29999984,29999984),z=number(args[4],-29999984,29999984);
     if(!target.isChunkLoaded(x>>4,z>>4))throw new IllegalArgumentException("Unloaded");
     org.bukkit.block.Block top=target.getHighestBlockAt(x,z);
     if(!top.getType().isSolid()||top.getY()+2>=target.getMaxHeight()||top.getType().name().matches(".*(MAGMA|CACTUS|CAMPFIRE).*"))throw new IllegalArgumentException("Unsafe surface");
     loc=top.getLocation().add(.5,1,.5);
    }
    if(op.equals("warp"))Objects.requireNonNull(Bukkit.getPlayerExact(args[2])).teleport(loc);else target.setSpawnLocation(loc);
    status="Check destination in game";return true;
   }
   if(op.equals("resume")){
    UUID id=UUID.fromString(args[1]);
    getConfig().set("until."+id,null);getConfig().set("reason."+id,null);saveConfig();
    status="Restriction removed for "+id;return true;
   }
   if(op.equals("cancel")){generation++;zone=null;total=0;pending=false;status="Generation stopped";return true;}
   Player p=Bukkit.getPlayerExact(args[1]);
   if(p==null)throw new IllegalArgumentException("Player offline");
   switch(op){
    case "view":focus=p.getUniqueId();sampled=0;break;
    case "hp":p.setHealth(number(args[2],1,(int)p.getMaxHealth()));break;
    case "food":p.setFoodLevel(number(args[2],0,20));p.setSaturation(0);break;
    case "xp":p.setLevel(number(args[2],0,10000));p.setExp(0);break;
    case "pause":{
     int minutes=number(args[2],0,43200);
     getConfig().set("until."+p.getUniqueId(),System.currentTimeMillis()+minutes*60000L);
     getConfig().set("reason."+p.getUniqueId(),String.join(" ",Arrays.copyOfRange(args,3,args.length)));
     saveConfig();if(minutes>0)p.kickPlayer("Access paused for "+minutes+" minutes. "+getConfig().getString("reason."+p.getUniqueId()));break;
    }
    case "slot":{
     Inventory inv=args[2].equals("ender")?p.getEnderChest():p.getInventory();
     int id=number(args[3],0,inv.getSize()-1);
     Material mat=Material.matchMaterial(args[4]);
     if(mat==null||!mat.isItem())throw new IllegalArgumentException("Invalid item");
     int n=number(args[5],0,Math.max(1,mat.getMaxStackSize()));
     inv.setItem(id,n==0?null:new ItemStack(mat,n));p.saveData();break;
    }
    case "pregen":{
     int r=number(args[2],1,48);if(zone!=null&&done<total)throw new IllegalArgumentException("Already generating");
     generation++;paused=false;pending=false;zone=p.getWorld();cx=p.getLocation().getBlockX()>>4;cz=p.getLocation().getBlockZ()>>4;
     radius=r;done=0;total=(2*r+1)*(2*r+1);break;
    }
    default:throw new IllegalArgumentException("Unknown operation");
   }
   status=op+" applied to "+p.getName();
  }catch(Exception e){status="Rejected: "+e.getMessage();}
  getLogger().info(status);return true;
 }
}
