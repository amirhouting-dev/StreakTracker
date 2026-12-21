// Caches the app so it opens offline. Bump VERSION when you change files.
const VERSION='streak-v28',FILES=['./','index.html','manifest.json','icon-192.png','icon-512.png','icon-180.png',...['30d158','0a84ff','ff9500','ff375f','bf5af2','ffd60a','64d2ff'].flatMap(c=>['manifest-'+c+'.json','icons/'+c+'-192.png'])];
self.addEventListener('install',e=>{e.waitUntil(caches.open(VERSION).then(c=>c.addAll(FILES)));self.skipWaiting()});
self.addEventListener('activate',e=>{e.waitUntil(caches.keys().then(ks=>Promise.all(ks.filter(k=>k!==VERSION).map(k=>caches.delete(k)))));self.clients.claim()});
self.addEventListener('fetch',e=>{if(e.request.method!=='GET'||new URL(e.request.url).origin!==location.origin)return;e.respondWith(fetch(e.request).then(r=>{const c=r.clone();caches.open(VERSION).then(x=>x.put(e.request,c));return r}).catch(()=>caches.match(e.request,{ignoreSearch:true}).then(r=>r||caches.match('index.html'))))});

// Push alerts from Sparky.
self.addEventListener('push',e=>{let d={};try{d=e.data.json()}catch(x){d={title:'Streak',body:e.data?.text()||''}}
 e.waitUntil(self.registration.showNotification(d.title||'Streak',{body:d.body||'',icon:'icon-192.png',badge:'icon-192.png',tag:d.tag||'streak',renotify:true,data:{url:d.url||''}}))});
self.addEventListener('notificationclick',e=>{e.notification.close();const url=new URL('./'+(e.notification.data?.url||''),self.registration.scope).href;
 e.waitUntil(clients.matchAll({type:'window',includeUncontrolled:true}).then(cs=>{for(const c of cs){if('focus' in c){c.navigate?.(url);return c.focus()}}return clients.openWindow(url)}))});
