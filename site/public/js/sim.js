// Room simulation: world, navigation, chores, user control.
// ---- the room, navigation and chores ----
function tbWorldNew(){
  var W={tables:[
      {x:-1.35,z:1.3,w:0.8,d:0.46,h:0.37,e:[0,-1],kind:'table',name:'the far left table'},
      {x:1.35,z:1.3,w:0.8,d:0.46,h:0.37,e:[0,-1],kind:'table',name:'the far right table'},
      {x:-1.55,z:-1.25,w:0.8,d:0.46,h:0.37,e:[0,1],kind:'table',bag:true,name:'the delivery table'},
      {x:-2.2,z:0.15,w:0.4,d:0.9,h:0.37,e:[1,0],kind:'shelf',name:'the pantry shelf'},
      {x:1.55,z:-1.2,w:0.8,d:0.44,h:0.37,e:[0,1],kind:'rack',name:'the dishwasher rack'},
      {x:2.2,z:0.15,w:0.4,d:0.9,h:0.37,e:[-1,0],kind:'counter',name:'the counter'}],
    obst:[{x:1.55,z:-1.72,w:0.84,d:0.56,h:0.62,kind:'washer',name:'dishwasher'}],
    cups:[], slots:[], dust:[], pile:[0,-1.9], dustT:0, resetT:{groc:0,dish:0}, N:108, cell:0.05, half:2.7};
  W.tables.forEach(function(t,ti){t.busy=null; var half=t.e[0]?t.w/2:t.d/2; [-0.26,0,0.26].forEach(function(o){W.slots.push({x:t.x+t.e[0]*(half-0.1)+(t.e[0]?0:o),z:t.z+t.e[1]*(half-0.1)+(t.e[0]?o:0),table:ti,claim:null});});});
  function item(si,set,name,col,shape,r,hh,sx,sz){var s=W.slots[si];W.cups.push({x:s.x,z:s.z,y:W.tables[s.table].h+hh,table:s.table,home:si,set:set,name:name,col:tbSrgb(col),shape:shape,r:r,hh:hh,sx:sx,sz:sz,held:false,claim:null});}
  item(0,'cups','red cup','#E5484D','cyl',0.03,0.045); item(1,'cups','blue cup','#0B6BF2','cyl',0.03,0.045); item(2,'cups','yellow cup','#F5A524','cyl',0.03,0.045);
  item(6,'groc','soup can','#30A46C','cyl',0.031,0.05); item(7,'groc','cereal box','#F76B15','box',0,0.065,0.05,0.085); item(8,'groc','jam jar','#8E4EC6','cyl',0.028,0.04);
  item(12,'dish','bowl','#FFFFFF','cyl',0.04,0.028); item(13,'dish','mug','#FFFFFF','cyl',0.03,0.04); item(14,'dish','glass','#CFE8F5','cyl',0.027,0.05);
  tbScatter(W);
  var N=W.N,g=new Uint8Array(N*N),inf=0.21;
  for(var j=0;j<N;j++)for(var i=0;i<N;i++){var x=-W.half+(i+0.5)*W.cell,z=-W.half+(j+0.5)*W.cell,bk=(Math.abs(x)>W.half-0.25||Math.abs(z)>W.half-0.25)?1:0;
    W.tables.concat(W.obst).forEach(function(o){ if(Math.abs(x-o.x)<o.w/2+inf&&Math.abs(z-o.z)<o.d/2+inf)bk=1;});
    g[j*N+i]=bk;}
  W.grid=g; W.base=g; return W;
}
var TB_ROLE={cups:{dst:[0,1]},groc:{dst:[3]},dish:{dst:[5]}};
function tbScatter(W){W.dust=[];for(var i=0;i<22;i++)W.dust.push({x:(Math.random()*2-1)*0.9,z:-0.5+Math.random()*0.95,skip:false});}
function tbCell(W,x,z){var i=Math.floor((x+W.half)/W.cell),j=Math.floor((z+W.half)/W.cell); return (i<0||j<0||i>=W.N||j>=W.N)?-1:j*W.N+i;}
function tbBlocked(W,x,z){var c=tbCell(W,x,z); return c<0||W.grid[c]===1;}
function tbSolidHit(W,x,z,rad){ // manual driving: the real footprint, not the inflated one
  if(Math.abs(x)>W.half-0.2||Math.abs(z)>W.half-0.2)return true;
  return W.tables.concat(W.obst).some(function(o){return Math.abs(x-o.x)<o.w/2+rad&&Math.abs(z-o.z)<o.d/2+rad;});
}
function tbLOS(W,a,b){var d=Math.hypot(b[0]-a[0],b[1]-a[1]),n=Math.ceil(d/0.02);for(var i=0;i<=n;i++){var t=n?i/n:0;if(tbBlocked(W,a[0]+(b[0]-a[0])*t,a[1]+(b[1]-a[1])*t))return false;}return true;}
function tbFree(W,x,z){ // nearest unblocked point
  if(!tbBlocked(W,x,z))return [x,z];
  for(var r=1;r<40;r++)for(var k=0;k<24;k++){var a=k/24*6.2832,px=x+Math.cos(a)*r*0.04,pz=z+Math.sin(a)*r*0.04;if(!tbBlocked(W,px,pz))return [px,pz];}
  return null;
}
function tbPath(W,from,to,avoid){ // A* on the inflated grid (other robots stamped in), then string-pulled
  W.grid=W.base;
  if(avoid&&avoid.length){var gg=new Uint8Array(W.base),n2=W.N; avoid.forEach(function(a){ if(Math.hypot(a[0]-to[0],a[1]-to[1])<0.3)return; for(var dj=-9;dj<=9;dj++)for(var di=-9;di<=9;di++){var x=a[0]+di*W.cell,z=a[1]+dj*W.cell; if(Math.hypot(di,dj)*W.cell>0.45||Math.hypot(x-from[0],z-from[1])<0.12)continue; var cc=tbCell(W,x,z); if(cc>=0)gg[cc]=1;} }); W.grid=gg;}
  var res=tbPath0(W,from,to); W.grid=W.base; return res;
}
function tbPath0(W,from,to){
  var s=tbFree(W,from[0],from[1]),e=tbFree(W,to[0],to[1]); if(!s||!e)return null;
  var N=W.N,start=tbCell(W,s[0],s[1]),goal=tbCell(W,e[0],e[1]),G=new Float32Array(N*N).fill(1e9),came=new Int32Array(N*N).fill(-1),closed=new Uint8Array(N*N),heap=[[0,start]];
  G[start]=0; var gi=goal%N,gj=(goal-gi)/N,found=false;
  function push(f,c){heap.push([f,c]);var i=heap.length-1;while(i>0){var p=(i-1)>>1;if(heap[p][0]<=heap[i][0])break;var t=heap[p];heap[p]=heap[i];heap[i]=t;i=p;}}
  function pop(){var top=heap[0],last=heap.pop();if(heap.length){heap[0]=last;var i=0;for(;;){var l=i*2+1,r=l+1,m=i;if(l<heap.length&&heap[l][0]<heap[m][0])m=l;if(r<heap.length&&heap[r][0]<heap[m][0])m=r;if(m===i)break;var t=heap[m];heap[m]=heap[i];heap[i]=t;i=m;}}return top;}
  while(heap.length){var cur=pop()[1]; if(closed[cur])continue; closed[cur]=1; if(cur===goal){found=true;break;}
    var ci=cur%N,cj=(cur-ci)/N;
    for(var dj=-1;dj<=1;dj++)for(var di=-1;di<=1;di++){ if(!di&&!dj)continue; var ni=ci+di,nj=cj+dj; if(ni<0||nj<0||ni>=N||nj>=N)continue; var nb=nj*N+ni; if(W.grid[nb]||closed[nb])continue;
      if(di&&dj&&(W.grid[cj*N+ni]||W.grid[nj*N+ci]))continue;
      var ng=G[cur]+(di&&dj?1.4142:1); if(ng<G[nb]){G[nb]=ng;came[nb]=cur;push(ng+Math.hypot(ni-gi,nj-gj),nb);}}
  }
  if(!found)return null;
  var pts=[],c=goal; while(c>=0){var i2=c%N,j2=(c-i2)/N;pts.push([-W.half+(i2+0.5)*W.cell,-W.half+(j2+0.5)*W.cell]);c=came[c];} pts.reverse(); pts[0]=s; pts[pts.length-1]=e;
  var out=[pts[0]],k=0; while(k<pts.length-1){var m2=pts.length-1; while(m2>k+1&&!tbLOS(W,pts[k],pts[m2]))m2--; out.push(pts[m2]); k=m2;}
  return out;
}
function tbWrap(a){while(a>Math.PI)a-=6.2832;while(a<-Math.PI)a+=6.2832;return a;}
// where to stand to reach a spot on a table with the left gripper: {pre:[x,z], heading}
function tbDock(W,table,x,z){
  var t=W.tables[table],opts=[[0,-1,z-(t.z-t.d/2)],[0,1,(t.z+t.d/2)-z],[-1,0,x-(t.x-t.w/2)],[1,0,(t.x+t.w/2)-x]].sort(function(a,b){return a[2]-b[2];});
  for(var i=0;i<opts.length;i++){var o=opts[i]; if(o[2]>0.16)break; var fx=-o[0],fz=-o[1],lx=fz,lz=-fx; // forward points into the table; left = up x forward
    var dx=x-fx*0.282-lx*0.1234,dz=z-fz*0.282-lz*0.1234,pre=[dx-fx*0.22,dz-fz*0.22];
    if(!tbBlocked(W,pre[0],pre[1]))return {pre:pre,dock:[dx,dz],heading:Math.atan2(fx,fz)};}
  return null;
}
function tbSimNew(W,id,px,pz,heading,role){
  return {W:W,id:id,role:role||'cups',all:[],px:px,pz:pz,heading:heading,vals:{L3:-0.21,R3:-0.21,lift:-0.01},wl:0,wr:0,steps:[],path:null,goal:null,hold:-1,arm:null,status:'',t:0,wait:0,stuck:0,force:0};
}
function tbRelease(S){var W=S.W; W.tables.forEach(function(t){if(t.busy===S.id)t.busy=null;}); W.cups.forEach(function(c){if(c.claim===S.id)c.claim=null;}); W.slots.forEach(function(s){if(s.claim===S.id)s.claim=null;});}
function tbOthers(S){return S.all.filter(function(o){return o!==S;}).map(function(o){return [o.px,o.pz];});}
function tbYield(S,dt,dx,dz){ // 0 go, 1 wait, 2 replan. Lower ids go first; parked or waiting robots are driven around
  if(S.force>0){S.force-=dt;S.stuck=0;return 0;}
  var d0=Math.hypot(dx,dz)||1,fx=dx/d0,fz=dz/d0,res=0;
  S.all.forEach(function(o){ if(o===S)return; var ox=o.px-S.px,oz=o.pz-S.pz,d=Math.hypot(ox,oz); var ah=ox*fx+oz*fz,lat=Math.abs(ox*fz-oz*fx); if(ah<0.02||ah>0.6||lat>0.38)return;
    if(S.id>o.id&&o.path&&o.stuck<0.4)res=Math.max(res,1); else res=2; });
  if(res){S.stuck+=dt;} else S.stuck=0; return res;
}
function tbSimDrive(S,v,w,dt,free){ // differential drive; returns false if blocked
  var h=S.heading+w*dt,nx=S.px+Math.sin(h)*v*dt,nz=S.pz+Math.cos(h)*v*dt;
  if(!free&&tbSolidHit(S.W,nx,nz,0.17)){ if(tbSolidHit(S.W,S.px,S.pz,0.17)&&Math.hypot(nx,nz)<Math.hypot(S.px,S.pz)){} else {S.heading=h; return false;} }
  S.heading=h;S.px=nx;S.pz=nz; S.wl+=(v-w*0.105)/0.044*dt; S.wr+=(v+w*0.105)/0.044*dt; S.vals.wFL=S.vals.wBL=S.wl; S.vals.wFR=S.vals.wBR=S.wr; return true;
}
function tbToModel(S,bot,p){var dx=p[0]-S.px,dz=p[2]-S.pz,c=Math.cos(S.heading),s=Math.sin(S.heading);return [c*dx-s*dz,p[1]+bot.ymin,s*dx+c*dz];}
function tbToWorld(S,bot,p){var c=Math.cos(S.heading),s=Math.sin(S.heading);return [S.px+c*p[0]+s*p[2],p[1]-bot.ymin,S.pz-s*p[0]+c*p[2]];}
function tbGripWorld(S,bot){tbUpdate(bot,S.vals);var t=bot.tip.L;return tbToWorld(S,bot,tbAt(bot.groups[bot.idx.L4].m,[t[0],t[1],t[2]-0.02]));}
// step builders: each returns fn(dt) -> true when finished
function tbStepNav(S,to){var path=null,tries=0;return function(dt){
  if(!path){path=tbPath(S.W,[S.px,S.pz],to,tbOthers(S)); if(!path&&tries++<40){S.path=null;return false;} if(!path){path=tbPath(S.W,[S.px,S.pz],to);S.force=3;} if(!path){S.status="I can't find a way there.";S.steps=[];S.path=null;tbRelease(S);return true;} path.shift(); S.path=path;}
  if(!path.length){S.path=null;return true;}
  var p=path[0],dx=p[0]-S.px,dz=p[1]-S.pz,d=Math.hypot(dx,dz),last=path.length===1; if(d<(last?0.005:0.03)){path.shift();return false;}
  var y=tbYield(S,dt,dx,dz); if(y){ if((y===2&&S.stuck>0.35&&S.replanT!==path)||S.stuck>2.5){S.replanT=null;S.stuck=0.01;path=null;return false;} var e0=tbWrap(Math.atan2(dx,dz)-S.heading); tbSimDrive(S,0,Math.max(-2,Math.min(2,e0*4)),dt,true); return false; }
  var err=tbWrap(Math.atan2(dx,dz)-S.heading),w=Math.max(-2.4,Math.min(2.4,err*6)),v=Math.abs(err)<(d<0.05?0.08:0.4)?Math.min(0.45,d*2.5+(last?0.02:0.08),d/dt)*Math.cos(err):0;
  tbSimDrive(S,v,w,dt,true); return false;};}
function tbStepTo(S,pt,yieldTo,speed){return function(dt){var dx=pt[0]-S.px,dz=pt[1]-S.pz,d=Math.hypot(dx,dz); if(d<0.004)return true; if(yieldTo&&tbYield(S,dt,dx,dz)){return S.stuck>4;} var err=tbWrap(Math.atan2(dx,dz)-S.heading); if(Math.abs(err)>1.2)return true; tbSimDrive(S,Math.min(speed||0.16,d*2+0.02,d/dt),Math.max(-1.5,Math.min(1.5,err*5)),dt,true); return false;};}
function tbStepTurn(S,h){return function(dt){var err=tbWrap(h-S.heading); if(Math.abs(err)<0.015){S.heading=h;return true;} tbSimDrive(S,0,Math.max(-2.2,Math.min(2.2,err*5+(err>0?0.2:-0.2))),dt,true); return false;};}
function tbStepStraight(S,dist,speed){var left=Math.abs(dist),sg=dist<0?-1:1;return function(dt){var d=Math.min(left,speed*dt);tbSimDrive(S,sg*d/dt,0,dt,true);left-=d;return left<=1e-4;};}
function tbStepArm(S,bot,yWorld,dzModel){ // move the left gripper to a height (world) at its neutral reach; lift follows
  return function(dt){var ty=yWorld+bot.ymin,t=bot.tip.L,goal=[t[0],ty,t[2]+(dzModel||0)],lj=Math.max(-0.045,Math.min(0,ty-t[1]));
    if(!S.arm){tbUpdate(bot,S.vals);S.arm=tbAt(bot.groups[bot.idx.L4].m,t);}
    var a=S.arm,dx=goal[0]-a[0],dy=goal[1]-a[1],dz=goal[2]-a[2],d=Math.hypot(dx,dy,dz),st=0.22*dt,dl=lj-(S.vals.lift||0);
    S.vals.lift=(S.vals.lift||0)+Math.max(-0.05*dt,Math.min(0.05*dt,dl));
    if(d>st){a[0]+=dx/d*st;a[1]+=dy/d*st;a[2]+=dz/d*st;}else{a[0]=goal[0];a[1]=goal[1];a[2]=goal[2];}
    S.vals.L4=(S.vals.L4||0)*0.85; S.vals.clav=(S.vals.clav||0)*0.85; tbIK(bot,S.vals,'L',a); return d<=st&&Math.abs(dl)<0.002;};}
function tbStepGrip(S,mm){return function(dt){var c=-(S.vals.L5||0)*1000,d=mm-c,st=60*dt;if(Math.abs(d)<=st)c=mm;else c+=d>0?st:-st;S.vals.L5=S.vals.L6=-c/1000;S.vals.L7=S.vals.L5/0.0135;return c===mm;};}
function tbStepStow(S){return function(dt){var ok=true,tg={L1:0,L2:0,L3:-0.21,L4:0,lift:-0.01,clav:0};S.arm=null;for(var k in tg){var c=S.vals[k]||0,d=tg[k]-c,st=(k==='lift'?0.05:1.2)*dt;if(Math.abs(d)>st){ok=false;c+=d>0?st:-st;}else c=tg[k];S.vals[k]=c;}return ok;};}
function tbStepDo(fn){return function(){fn();return true;};}
function tbTaskPick(S,bot,ci){
  var c=S.W.cups[ci],dk=tbDock(S.W,c.table,c.x,c.z); if(!dk){S.status="I can't reach the "+c.name+' from here.';return;}
  var tb=S.W.tables[c.table]; tb.busy=S.id; c.claim=S.id;
  S.goal=[c.x,c.y,c.z]; S.status='Fetching the '+c.name+'.';
  S.steps=[tbStepNav(S,dk.pre),tbStepTurn(S,dk.heading),tbStepDo(function(){S.status='Lining up the gripper.';}),tbStepGrip(S,0),tbStepArm(S,bot,c.y+0.005),tbStepTo(S,dk.dock),
    tbStepDo(function(){S.status='Closing on the '+c.name+'.';}),tbStepGrip(S,c.shape==='box'?12:19),tbStepDo(function(){S.from=c.table;c.held=true;S.hold=ci;c.table=-1;}),tbStepArm(S,bot,c.y+0.06),tbStepStraight(S,-0.22,0.2),
    tbStepDo(function(){S.goal=null;tbRelease(S);c.claim=S.id;S.status='Got the '+c.name+'. Click a surface to set it down.';})];
}
function tbTaskPlace(S,bot,ti,x,z){
  var W=S.W,c=W.cups[S.hold],top=W.tables[ti].h+c.hh,s=null,dk=null;
  var free=W.slots.filter(function(q){return q.table===ti&&(q.claim==null||q.claim===S.id)&&!W.cups.some(function(k){return !k.held&&Math.hypot(k.x-q.x,k.z-q.z)<0.05;});}).sort(function(a,b){return Math.hypot(a.x-x,a.z-z)-Math.hypot(b.x-x,b.z-z);});
  if(!free.length){S.status='No room on '+W.tables[ti].name+'.';return;}
  for(var i=0;i<free.length&&!dk;i++){s=free[i];dk=tbDock(W,ti,s.x,s.z);}
  if(!dk){S.status="I can't reach that from any side.";return;}
  W.tables[ti].busy=S.id; s.claim=S.id;
  S.goal=[s.x,top,s.z]; S.status='Carrying the '+c.name+' to '+W.tables[ti].name+'.';
  S.steps=[tbStepNav(S,dk.pre),tbStepTurn(S,dk.heading),tbStepArm(S,bot,top+0.05),tbStepTo(S,dk.dock),tbStepDo(function(){S.status='Setting it down.';}),tbStepArm(S,bot,top+0.004),
    tbStepGrip(S,0),tbStepDo(function(){c.held=false;c.x=s.x;c.z=s.z;c.y=top;c.table=ti;S.hold=-1;}),tbStepStraight(S,-0.22,0.2),tbStepStow(S),
    tbStepDo(function(){S.goal=null;tbRelease(S);S.status='Done.';})];
}
function tbTaskGo(S,x,z){S.goal=[x,0.01,z];S.status='Driving there, around anything in the way.';S.steps=[tbStepNav(S,[x,z]),tbStepDo(function(){S.goal=null;S.status=S.hold>=0?'Here. Click a surface to set it down.':'Here.';})];}
// what is under the cursor: ray from eye e along d
function tbPickRay(S,e,d){
  var W=S.W,best=null,bt=1e9,i;
  function hitBox(o,h,kind,idx){for(var k=0;k<3;k++){} var tmin=-1e9,tmax=1e9,lo=[o.x-o.w/2,0,o.z-o.d/2],hi=[o.x+o.w/2,h,o.z+o.d/2];
    for(var a=0;a<3;a++){if(Math.abs(d[a])<1e-9){if(e[a]<lo[a]||e[a]>hi[a])return;}else{var t1=(lo[a]-e[a])/d[a],t2=(hi[a]-e[a])/d[a];if(t1>t2){var q=t1;t1=t2;t2=q;}if(t1>tmin)tmin=t1;if(t2<tmax)tmax=t2;}}
    if(tmin<=tmax&&tmin>0&&tmin<bt){bt=tmin;best={kind:kind,idx:idx,p:[e[0]+d[0]*tmin,e[1]+d[1]*tmin,e[2]+d[2]*tmin]};}}
  W.tables.forEach(function(t,k){hitBox(t,t.h,'table',k);});
  W.obst.forEach(function(o,k){hitBox(o,o.h,'obst',k);});
  for(i=0;i<W.cups.length;i++){var c=W.cups[i],ox=e[0]-c.x,oy=e[1]-c.y,oz=e[2]-c.z,b=ox*d[0]+oy*d[1]+oz*d[2],cc=ox*ox+oy*oy+oz*oz-0.07*0.07,disc=b*b-cc; if(disc>0){var t=-b-Math.sqrt(disc); if(t>0&&t<bt+0.08){bt=Math.min(bt,t);best={kind:'cup',idx:i};}}}
  if(!best&&d[1]<-1e-4){var tf=-e[1]/d[1];best={kind:'floor',p:[e[0]+d[0]*tf,0,e[2]+d[2]*tf]};}
  return best;
}
function tbSimClick(S,bot,hit){
  if(!hit)return; S.steps=[]; S.path=null; S.arm=null; tbRelease(S); if(S.hold>=0)S.W.cups[S.hold].claim=S.id;
  if(hit.kind==='cup'){ if(S.W.cups[hit.idx].held){S.status=S.hold===hit.idx?'Already holding it. Click a surface to set it down.':'Another robot has that one.';} else if(S.hold>=0){S.status='One thing at a time. Click a surface to set this down first.';} else tbTaskPick(S,bot,hit.idx); }
  else if(hit.kind==='table'){ if(S.hold>=0)tbTaskPlace(S,bot,hit.idx,hit.p[0],hit.p[2]); else {var f=tbFree(S.W,hit.p[0],hit.p[2]); if(f)tbTaskGo(S,f[0],f[1]); S.status='Heading over to '+S.W.tables[hit.idx].name+'.';} }
  else if(hit.kind==='obst'){var g=tbFree(S.W,hit.p[0],hit.p[2]); if(g)tbTaskGo(S,g[0],g[1]); S.status='That '+S.W.obst[hit.idx].name+' stays put. I will pull up beside it.';}
  else if(hit.kind==='floor'){ if(Math.abs(hit.p[0])>S.W.half-0.3||Math.abs(hit.p[2])>S.W.half-0.3){S.status='That is outside the room.';return;} var fr=tbFree(S.W,hit.p[0],hit.p[2]); if(fr)tbTaskGo(S,fr[0],fr[1]); }
}
function tbAuto(S,bot,dt){ // each robot has a chore: shuttle cups, put groceries away, unload the dishwasher, or sweep
  if(S.steps.length)return; if(S.wait>0){S.wait-=dt;return;}
  if(S.role==='sweep'){tbAutoSweep(S,bot);return;}
  var W=S.W,opts=[],R=TB_ROLE[S.role],set=S.role,dst=R.dst;
  if(S.hold<0){
    W.cups.forEach(function(c,k){ if(c.set!==set||c.held||c.claim!=null||c.table<0||W.tables[c.table].busy!=null)return; if(set!=='cups'&&dst.indexOf(c.table)>=0)return; opts.push(k); });
    if(opts.length){tbTaskPick(S,bot,opts[Math.floor(Math.random()*opts.length)]); if(!S.steps.length){tbRelease(S);S.wait=1;}}
    else { S.wait=0.8; if(set!=='cups'&&W.cups.every(function(c){return c.set!==set||(!c.held&&dst.indexOf(c.table)>=0);})){ W.resetT[set]+=0.8; if(W.resetT[set]>4){W.resetT[set]=0; W.cups.forEach(function(c){ if(c.set===set){var s=W.slots[c.home];c.x=s.x;c.z=s.z;c.table=s.table;c.y=W.tables[s.table].h+c.hh;} });} } }
  } else {
    var held=W.cups[S.hold],d2=TB_ROLE[held.set].dst;
    W.slots.forEach(function(s){ if(d2.indexOf(s.table)<0||s.claim!=null||W.tables[s.table].busy!=null||(d2.length>1&&s.table===S.from))return; if(!W.cups.some(function(c){return !c.held&&Math.hypot(c.x-s.x,c.z-s.z)<0.05;}))opts.push(s); });
    if(opts.length){var s=opts[Math.floor(Math.random()*opts.length)]; tbTaskPlace(S,bot,s.table,s.x,s.z); if(!S.steps.length){tbRelease(S);held.claim=S.id;S.wait=1;}} else S.wait=0.8;
  }
}
function tbBroom(S,bot){ // broom held in the left gripper: grip point, floor point (world) and the head's offset in the robot frame
  tbUpdate(bot,S.vals); var m=bot.groups[bot.idx.L4].m,tip=tbAt(m,bot.tip.L),d=[m[2],m[6],m[10]],len=d[1]<-0.05?Math.min(0.9,(tip[1]-bot.ymin)/-d[1]):0.5;
  var fm=[tip[0]+d[0]*len,bot.ymin+0.02,tip[2]+d[2]*len],am=[tip[0]-d[0]*0.22,tip[1]-d[1]*0.22,tip[2]-d[2]*0.22];
  return {a:tbToWorld(S,bot,am),b:tbToWorld(S,bot,fm),bx:fm[0],bz:fm[2]};
}
function tbAutoSweep(S,bot){
  var W=S.W,P=W.pile,best=null,bd=0.3; S.vals.L1=0;S.vals.L2=0.05;S.vals.L3=0.52;S.vals.L4=0;S.vals.L5=S.vals.L6=-0.02;S.vals.L7=S.vals.L5/0.0135;S.vals.lift=-0.03;
  W.dust.forEach(function(q){var d=Math.hypot(q.x-P[0],q.z-P[1]); if(!q.skip&&d>bd){bd=d;best=q;}});
  if(!best){ S.wait=0.8; W.dustT+=0.8; if(W.dustT>5){W.dustT=0;tbScatter(W);} return; }
  var br=tbBroom(S,bot),ux=P[0]-best.x,uz=P[1]-best.z,ul=Math.hypot(ux,uz); ux/=ul;uz/=ul; var lx=uz,lz=-ux;
  var st=[best.x-ux*(0.12+br.bz)-lx*br.bx,best.z-uz*(0.12+br.bz)-lz*br.bx],en=[P[0]-ux*(0.1+br.bz)-lx*br.bx,P[1]-uz*(0.1+br.bz)-lz*br.bx];
  if(tbBlocked(W,st[0],st[1])||!tbLOS(W,st,en)){best.skip=true;return;}
  S.status='Sweeping.';
  S.steps=[tbStepNav(S,st),tbStepTurn(S,Math.atan2(ux,uz)),tbStepDo(function(){S.pushing=true;}),tbStepTo(S,en,true,0.26),tbStepDo(function(){S.pushing=false;best.skip=Math.hypot(best.x-P[0],best.z-P[1])>0.3;}),tbStepStraight(S,-0.3,0.25)];
}
function tbSimStep(S,bot,dt){
  S.t+=dt; var n=0; while(S.steps.length&&n++<4){ if(S.steps[0](dt)){S.steps.shift();} else break; }
  if(S.hold>=0){var g=tbGripWorld(S,bot),c=S.W.cups[S.hold];c.x=g[0];c.y=g[1];c.z=g[2];}
  if(S.role==='sweep'){ S.vals.L1=S.pushing?0.12*Math.sin(S.t*7):0; var br=tbBroom(S,bot); S.broom=br;
    if(S.pushing){var fx=Math.sin(S.heading),fz=Math.cos(S.heading); S.W.dust.forEach(function(q){var ox=q.x-br.b[0],oz=q.z-br.b[2],al=ox*fx+oz*fz,la=ox*fz-oz*fx; if(Math.abs(la)<0.16&&al<0.03&&al>-0.12){q.x+=fx*(0.03-al);q.z+=fz*(0.03-al);} });} }
}
function tbSimStatic(W){ // furniture: sampled into splats, and used as pick occluders
  var o={boxes:[],cyls:[],shadows:[]},wood=tbSrgb('#E3D2B8'),metal=tbSrgb('#B9BCC2'),white=tbSrgb('#F2F2F4'),steel=tbSrgb('#9EA3AB');
  function box(x,y,z,sx,sy,sz,col){o.boxes.push({x:x,y:y,z:z,sx:sx,sy:sy,sz:sz,col:col});}
  W.tables.forEach(function(t){ o.shadows.push({x:t.x,z:t.z,sx:t.w+0.04,sz:t.d+0.04});
    if(t.kind==='table'){ box(t.x,t.h-0.0125,t.z,t.w,0.025,t.d,wood); [[-1,-1],[1,-1],[1,1],[-1,1]].forEach(function(s){box(t.x+s[0]*(t.w/2-0.03),(t.h-0.025)/2,t.z+s[1]*(t.d/2-0.03),0.03,t.h-0.025,0.03,metal);});
      if(t.bag){box(t.x+0.05,t.h+0.13,t.z-t.e[1]*0.1,0.2,0.26,0.13,tbSrgb('#C8A37A'));} }
    else if(t.kind==='shelf'){ var bx=t.x-t.e[0]*(t.w/2-0.01); box(t.x,t.h-0.01,t.z,t.w,0.02,t.d,wood); box(t.x,0.66,t.z,t.w,0.02,t.d,wood); box(t.x,0.92,t.z,t.w,0.02,t.d,wood); box(t.x,0.04,t.z,t.w,0.02,t.d,wood);
      box(t.x,0.465,t.z-t.d/2+0.01,t.w,0.93,0.02,wood); box(t.x,0.465,t.z+t.d/2-0.01,t.w,0.93,0.02,wood); box(bx,0.465,t.z,0.02,0.93,t.d,wood);
      box(t.x,0.72,t.z-0.25,0.09,0.1,0.14,tbSrgb('#0B6BF2')); box(t.x,0.74,t.z+0.05,0.07,0.14,0.07,tbSrgb('#E5484D')); o.cyls.push({x:t.x,y:0.67,z:t.z+0.28,r:0.04,h:0.11,col:tbSrgb('#F5A524')}); }
    else if(t.kind==='counter'){ box(t.x,(t.h-0.03)/2,t.z,t.w-0.03,t.h-0.03,t.d-0.03,white); box(t.x,t.h-0.015,t.z,t.w,0.03,t.d,tbSrgb('#3A3A3C')); }
    else if(t.kind==='rack'){ box(t.x,t.h-0.008,t.z,t.w,0.016,t.d,metal); box(t.x,t.h+0.02,t.z+t.d/2-0.008,t.w,0.04,0.016,metal); box(t.x-t.w/2+0.008,t.h+0.02,t.z,0.016,0.04,t.d,metal); box(t.x+t.w/2-0.008,t.h+0.02,t.z,0.016,0.04,t.d,metal);
      box(t.x,0.12,t.z+0.04,t.w,0.025,t.d+0.1,steel); }
  });
  W.obst.forEach(function(b){box(b.x,b.h/2,b.z,b.w,b.h,b.d,steel);o.shadows.push({x:b.x,z:b.z,sx:b.w+0.05,sz:b.d+0.05});});
  return o;
}
function tbSimWorld(S){ // things that move: items, dust, the broom
  var W=S.W,o={boxes:[],cyls:[],shadows:[]},wood=tbSrgb('#E3D2B8'),white=tbSrgb('#F2F2F4');
  function box(x,y,z,sx,sy,sz,col){o.boxes.push({x:x,y:y,z:z,sx:sx,sy:sy,sz:sz,col:col});}
  W.cups.forEach(function(c){ if(c.shape==='box')box(c.x,c.y,c.z,c.sx,c.hh*2,c.sz,c.col); else o.cyls.push({x:c.x,y:c.y-c.hh,z:c.z,r:c.r,h:c.hh*2,col:c.col}); });
  var dark=tbSrgb('#55585E'); W.dust.forEach(function(q){box(q.x,0.02,q.z,0.03,0.016,0.03,dark);});
  box(W.pile[0],0.022,W.pile[1]-0.12,0.3,0.02,0.2,tbSrgb('#0B6BF2'));
  S.all.forEach(function(r){ if(!r.broom)return; var a=r.broom.a,bb=r.broom.b,lx=Math.cos(r.heading),lz=-Math.sin(r.heading);
    o.boxes.push({M:m4beam(a,bb,0.02),col:wood}); o.boxes.push({M:m4beam([bb[0]-lx*0.15,0.03,bb[2]-lz*0.15],[bb[0]+lx*0.15,0.03,bb[2]+lz*0.15],0.055),col:tbSrgb('#E5484D')}); });
  return o;
}
