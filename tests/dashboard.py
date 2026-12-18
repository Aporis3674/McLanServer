"""Run with Python, Playwright and Chromium. No server or account required."""
from pathlib import Path
from playwright.sync_api import sync_playwright
import base64,shutil
root=Path(__file__).resolve().parents[1];s=(root/'dashboard.html').read_text().replace('__LOCALIZATION__',base64.b64encode((root/'locales.json').read_bytes()).decode()).replace('__PREFS__','')
s=s.replace('else watch()','else {state.role="Owner";render()}')
with sync_playwright() as pw:
 b=pw.chromium.launch(executable_path=shutil.which('chromium'),args=['--no-sandbox'])
 page=b.new_page(viewport={'width':1278,'height':790})
 errors=[];page.on('pageerror',lambda e:errors.append(str(e)))
 page.route('http://localhost/',lambda r:r.fulfill(body=s,content_type='text/html'))
 page.goto('http://localhost/')
 page.set_default_timeout(2500)
 page.evaluate("""window.calls=[];api=(op,args)=>calls.push([op,args]);state.servers=[{name:'Grove',mc:'1.21.1',loader:'fabric',ram:4,port:25565}];render(true);chooseIcon(state.servers[0]);hide();showTypes();hide()""")
 page.evaluate("""state.task={busy:true,action:'new',lines:[],prompt:{id:'v',kind:'menu',label:'Choose a Minecraft version',items:['26.4.1','26.4','26.3','26.2','26.1.2','26.1.1','26.1','1.21.11','1.21.10','1.21.9','1.21.8','1.21.7','1.21.6','1.21.5','1.21.4','1.21.3','1.21.2','1.21.1','1.21','1.20.6',...Array.from({length:85},(_,i)=>'1.'+(20-Math.floor(i/6))+'.'+(5-i%6))],selected:0}};taskView()""")
 for lang,zoom,width in [('en',100,1278),('fa',120,930),('fa',100,1278),('en',90,440),('de',110,720),('en',100,1278)]:
  page.set_viewport_size({'width':width,'height':790})
  page.evaluate(f"storage.lang='{lang}';storage.zoom='{zoom}';look()")
  page.evaluate('Promise.all(modal.getAnimations({subtree:true}).map(a=>a.finished))')
  data=page.evaluate("""[modal.getBoundingClientRect().width,modal.getBoundingClientRect().height,modal.scrollWidth-modal.clientWidth,modal.querySelectorAll('.versions button .pixel').length,modal.querySelectorAll('h2 .pixel').length]""")
  print(lang,zoom,width,data)
  assert abs(width-data[0])<2 and abs(data[1]-790)<2 and data[2]<2 and data[3:]==[105,1]
  assert page.evaluate("[...modal.querySelectorAll('img')].every(img=>img.complete && img.naturalWidth>0)")
  page.fill('#filter','۱.۲۱.۱')
  assert page.locator('.versions button').first.inner_text()=='1.21.1'
  page.fill('#filter','999')
  assert page.locator('#none').is_visible()
  page.fill('#filter','')
  assert page.locator('.versions button').first.inner_text()=='26.4.1'
 page.fill('#filter','1.21.1')
 page.keyboard.press('ArrowDown');page.keyboard.press('Enter')
 assert page.evaluate('calls.at(-1)[1].value')==17
 page.evaluate("""hide();state.task={busy:false,running:false,lines:[]};render(true)""")
 page.click('[data-act="more:0"]')
 assert page.locator('.manageGrid button').count()==page.locator('.manageGrid button :is(img,svg)').count()
 page.evaluate("state.servers.unshift({name:'Other',loader:'vanilla',mc:'1.21'})")
 page.click('[data-act="import:0"]')
 assert page.evaluate("calls.at(-1)[1].name")=='Grove'
 page.evaluate("state.servers.shift()")
 assert page.evaluate("calls.at(-1)[1].action")=='import'
 page.evaluate("""hide();state.task={busy:true,running:true,current:'Grove',instance:'demo',action:'play',lines:[]};render(true)""")
 page.click('[data-act="more:0"]')
 page.click('[data-act="restart:0"]')
 page.click('[data-act="confirmControl:restart"]')
 assert page.evaluate("calls.at(-1)")==['restart',{'instance':'demo'}]
 page.evaluate("""hide();state.task={busy:true,running:false,action:'new',progress:0,lines:[]};taskView()""")
 page.click('dialog [data-act=cancelDownload]')
 assert page.evaluate("calls.at(-1)[0]")=='cancel'
 page.evaluate("hide();state.task={busy:true,action:'new',lines:[]};ask({kind:'menu',label:'Select version of a mod',items:['Build A','Build B']},state.task)")
 assert page.locator('dialog h2').inner_text()=='Select version of a mod'
 page.evaluate("hide();state.task={busy:true,running:true,instance:'demo',current:'Grove',lines:[],console:[],action:'play'};taskView()")
 assert page.locator('dialog summary img').count()>=4
 assert not errors,errors
 print('passed')
