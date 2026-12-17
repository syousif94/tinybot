// Rig maths: matrices, joints, forward kinematics, arm IK, whole-body IK.
// ---- tinybot drawing core ----
function tbB64(s, signed16){
  var bin=atob(s), n=signed16?bin.length>>1:bin.length, a=signed16?new Int16Array(n):new Int8Array(n);
  if(signed16){for(var k=0;k<n;k++){var v=(bin.charCodeAt(2*k+1)<<8)|bin.charCodeAt(2*k); a[k]=v>32767?v-65536:v;}}
  else{for(var i=0;i<n;i++){var b=bin.charCodeAt(i); a[i]=b>127?b-256:b;}}
  return a;
}

function tbMul(a,b,o){
  for(var r=0;r<3;r++){var a0=a[r*4],a1=a[r*4+1],a2=a[r*4+2];
    o[r*4]=a0*b[0]+a1*b[4]+a2*b[8]; o[r*4+1]=a0*b[1]+a1*b[5]+a2*b[9]; o[r*4+2]=a0*b[2]+a1*b[6]+a2*b[10]; o[r*4+3]=a0*b[3]+a1*b[7]+a2*b[11]+a[r*4+3];}
  return o;
}
function tbLocal(g,v,o){
  o[0]=1;o[1]=0;o[2]=0;o[3]=0;o[4]=0;o[5]=1;o[6]=0;o[7]=0;o[8]=0;o[9]=0;o[10]=1;o[11]=0;
  var x=g.axis[0],y=g.axis[1],z=g.axis[2];
  if(g.kind==='slide'){o[3]=x*v;o[7]=y*v;o[11]=z*v;}
  else if(g.kind==='rot'){var c=Math.cos(v),s=Math.sin(v),t=1-c,p=g.pivot;
    o[0]=t*x*x+c;o[1]=t*x*y-s*z;o[2]=t*x*z+s*y;o[4]=t*x*y+s*z;o[5]=t*y*y+c;o[6]=t*y*z-s*x;o[8]=t*x*z-s*y;o[9]=t*y*z+s*x;o[10]=t*z*z+c;
    o[3]=p[0]-(o[0]*p[0]+o[1]*p[1]+o[2]*p[2]);o[7]=p[1]-(o[4]*p[0]+o[5]*p[1]+o[6]*p[2]);o[11]=p[2]-(o[8]*p[0]+o[9]*p[1]+o[10]*p[2]);}
  return o;
}
var tbL=new Float64Array(12), tbW=new Float64Array(12);
function tbUpdate(bot,vals){ // joint values -> per-group model matrices
  var gs=bot.groups;
  for(var i=0;i<gs.length;i++){var g=gs[i]; tbLocal(g,vals[g.id]||0,tbL); if(g.p<0)g.m.set(tbL); else tbMul(gs[g.p].m,tbL,g.m);}
}
function tbAt(m,p){return [m[0]*p[0]+m[1]*p[1]+m[2]*p[2]+m[3], m[4]*p[0]+m[5]*p[1]+m[6]*p[2]+m[7], m[8]*p[0]+m[9]*p[1]+m[10]*p[2]+m[11]];}


// draw the posed robot. o: {s,cx,cy,W,H,alpha,dim(fn id->mult),k(sketch 0..1),frame}


function tbSm(x,a,b){x=(x-a)/(b-a); x=x<0?0:x>1?1:x; return x*x*(3-2*x);}

// wire props (model coords) drawn with the same camera as a robot




// chore vignettes: each returns {vals, props}



// background scene: sketch close-up of the head -> whole robot -> three robots doing chores -> melts. sy = page scroll px

// three chores side by side (one on a narrow canvas)

// ---- playground ----
var TB_JOINTS=(function(){
  var j=[{id:'head',name:'Head turn',min:-70,max:70,unit:'°'},{id:'neck',name:'Head nod',min:-25,max:25,unit:'°'},{id:'lift',name:'Torso lift',min:-45,max:0,unit:'mm'}];
  [['L','Left'],['R','Right']].forEach(function(s){
    j.push({id:s[0]+'1',name:s[1]+' shoulder turn',min:-60,max:60,unit:'°'},{id:s[0]+'2',name:s[1]+' shoulder raise',min:-45,max:45,unit:'°'},
      {id:s[0]+'3',name:s[1]+' elbow',min:-75,max:35,unit:'°'},{id:s[0]+'4',name:s[1]+' wrist roll',min:-180,max:180,unit:'°'},{id:s[0]+'g',name:s[1]+' gripper',min:0,max:30,unit:'mm'});
  });
  return j;
})();
function tbJointGet(vals,jt){var id=jt.id; if(id.charAt(1)==='g')return -(vals[id.charAt(0)+'5']||0)*1000; if(id==='lift')return (vals.lift||0)*1000; return (vals[id]||0)*180/Math.PI;}
function tbJointSet(vals,jt,x){x=Math.max(jt.min,Math.min(jt.max,x)); var id=jt.id;
  if(id.charAt(1)==='g'){var s=id.charAt(0),v=-x/1000; vals[s+'5']=vals[s+'6']=v; vals[s+'7']=v/0.0135;}
  else if(id==='lift')vals.lift=x/1000; else vals[id]=x*Math.PI/180; return x;}
function tbJointPoint(bot,jt){var id=jt.id,gs=bot.groups,ix=bot.idx,s=id.charAt(0);
  if(id==='head')return tbAt(gs[ix.head].m,[0,0.29,0.0]);
  if(id==='lift')return tbAt(gs[ix.lift].m,[0,-0.07,-0.03]);
  if(id.charAt(1)==='g')return tbAt(gs[ix[s+'4']].m,bot.tip[s]);
  if(id.charAt(1)==='4')return tbAt(gs[ix[id]].m,bot[s+'roll']);
  return tbAt(gs[ix[id]].m,gs[ix[id]].pivot);}
function tbIK(bot,vals,side,target){ // damped least squares on shoulder turn, shoulder raise, elbow
  var ids=[side+'1',side+'2',side+'3'],lim=[[-1.05,1.05],[-0.79,0.79],[-1.31,0.61]],g4=bot.groups[bot.idx[side+'4']],tr=bot.tip[side];
  for(var it=0;it<10;it++){
    tbUpdate(bot,vals); var p=tbAt(g4.m,tr), e=[target[0]-p[0],target[1]-p[1],target[2]-p[2]];
    if(e[0]*e[0]+e[1]*e[1]+e[2]*e[2]<1e-8)break;
    var J=[],i,r,q;
    for(i=0;i<3;i++){var keep=vals[ids[i]]||0; vals[ids[i]]=keep+1e-3; tbUpdate(bot,vals); q=tbAt(g4.m,tr); vals[ids[i]]=keep; J.push([(q[0]-p[0])*1e3,(q[1]-p[1])*1e3,(q[2]-p[2])*1e3]);}
    var A=[[0,0,0],[0,0,0],[0,0,0]];
    for(r=0;r<3;r++)for(q=0;q<3;q++){A[r][q]=J[0][r]*J[0][q]+J[1][r]*J[1][q]+J[2][r]*J[2][q]+(r===q?0.0009:0);}
    var det=A[0][0]*(A[1][1]*A[2][2]-A[1][2]*A[2][1])-A[0][1]*(A[1][0]*A[2][2]-A[1][2]*A[2][0])+A[0][2]*(A[1][0]*A[2][1]-A[1][1]*A[2][0]);
    if(Math.abs(det)<1e-12)break;
    var y=[(e[0]*(A[1][1]*A[2][2]-A[1][2]*A[2][1])-A[0][1]*(e[1]*A[2][2]-A[1][2]*e[2])+A[0][2]*(e[1]*A[2][1]-A[1][1]*e[2]))/det,
           (A[0][0]*(e[1]*A[2][2]-A[1][2]*e[2])-e[0]*(A[1][0]*A[2][2]-A[1][2]*A[2][0])+A[0][2]*(A[1][0]*e[2]-e[1]*A[2][0]))/det,
           (A[0][0]*(A[1][1]*e[2]-e[1]*A[2][1])-A[0][1]*(A[1][0]*e[2]-e[1]*A[2][0])+e[0]*(A[1][0]*A[2][1]-A[1][1]*A[2][0]))/det];
    for(i=0;i<3;i++){var d=J[i][0]*y[0]+J[i][1]*y[1]+J[i][2]*y[2]; d=Math.max(-0.12,Math.min(0.12,d)); vals[ids[i]]=Math.max(lim[i][0],Math.min(lim[i][1],(vals[ids[i]]||0)+d));}
  }
  tbUpdate(bot,vals);
}
// ---- rig (inlined) and whole-body inverse kinematics ----
var TB_RIG={"ymin":-0.2684,"ymax":0.2751,"groups":[{"id":"base","parent":null,"kind":"fixed","pivot":[0,-0.27,0],"axis":[0,1,0]},{"id":"wBL","parent":"base","kind":"rot","pivot":[0.1125,-0.2245,-0.0555],"axis":[1,0,0]},{"id":"wBR","parent":"base","kind":"rot","pivot":[-0.1108,-0.2245,-0.0551],"axis":[1,0,0]},{"id":"wFL","parent":"base","kind":"rot","pivot":[0.1118,-0.2242,0.0544],"axis":[1,0,0]},{"id":"wFR","parent":"base","kind":"rot","pivot":[-0.1108,-0.2243,0.0545],"axis":[1,0,0]},{"id":"lift","parent":"base","kind":"slide","pivot":[0,-0.27,0],"axis":[0,1,0]},{"id":"clav","parent":"lift","kind":"rot","pivot":[0.0006,0.032,-0.03],"axis":[0,1,0]},{"id":"neck","parent":"clav","kind":"rot","pivot":[0,0.0657,0.0235],"axis":[1,0,0]},{"id":"head","parent":"neck","kind":"rot","pivot":[0,0.0899,0.0087],"axis":[0,1,0]},{"id":"L0","parent":"clav","kind":"fixed","pivot":[0,-0.27,0],"axis":[0,1,0]},{"id":"L1","parent":"clav","kind":"rot","pivot":[0.1256,0.092,0.0473],"axis":[0,1,0]},{"id":"L2","parent":"L1","kind":"rot","pivot":[0.1094,0.1239,0.0473],"axis":[1,0,0]},{"id":"L3","parent":"L2","kind":"rot","pivot":[0.1089,0.1832,-0.1218],"axis":[1,0,0]},{"id":"L4","parent":"L3","kind":"rot","pivot":[0.1227,0.1846,0.2124],"axis":[0,0,1]},{"id":"L5","parent":"L4","kind":"slide","pivot":[0,-0.27,0],"axis":[-1,0,0]},{"id":"L6","parent":"L4","kind":"slide","pivot":[0,-0.27,0],"axis":[1,0,0]},{"id":"L7","parent":"L4","kind":"rot","pivot":[0.1227,0.1846,0.2124],"axis":[0,0,1]},{"id":"R0","parent":"clav","kind":"fixed","pivot":[0,-0.27,0],"axis":[0,1,0]},{"id":"R1","parent":"clav","kind":"rot","pivot":[-0.1239,0.0922,0.0474],"axis":[0,1,0]},{"id":"R2","parent":"R1","kind":"rot","pivot":[-0.1399,0.1241,0.0477],"axis":[1,0,0]},{"id":"R3","parent":"R2","kind":"rot","pivot":[-0.1403,0.1835,-0.1215],"axis":[1,0,0]},{"id":"R4","parent":"R3","kind":"rot","pivot":[-0.1235,0.1859,0.2118],"axis":[0,0,1]},{"id":"R5","parent":"R4","kind":"slide","pivot":[0,-0.27,0],"axis":[1,0,0]},{"id":"R6","parent":"R4","kind":"slide","pivot":[0,-0.27,0],"axis":[-1,0,0]},{"id":"R7","parent":"R4","kind":"rot","pivot":[-0.1235,0.1859,0.2118],"axis":[0,0,1]}]};
function tbDecode(){
  var idx={}, gs=TB_RIG.groups.map(function(g,i){idx[g.id]=i; return {id:g.id,kind:g.kind,pivot:g.pivot,axis:g.axis,parent:g.parent,m:new Float64Array(12)};});
  gs.forEach(function(g){g.p=g.parent==null?-1:idx[g.parent];});
  var bot={groups:gs,idx:idx,ymin:TB_RIG.ymin,ymax:TB_RIG.ymax,tip:{}};
  ['L','R'].forEach(function(s){var p=gs[idx[s+'4']].pivot; bot.tip[s]=[p[0],p[1],p[2]+0.09]; bot[s+'roll']=[p[0],p[1],p[2]-0.17];});
  return bot;
}
TB_JOINTS.splice(3,0,{id:'clav',name:'Clavicle turn',min:-90,max:90,unit:'°'});
var tbJointPoint0=tbJointPoint;
tbJointPoint=function(bot,jt){ if(jt.id==='clav'){var g=bot.groups[bot.idx.clav];return tbAt(g.m,[g.pivot[0],0.066,g.pivot[2]+0.04]);} return tbJointPoint0(bot,jt); };
// Damped least squares over the whole upper body: spine lift, clavicle turn and both arms, toward one or two gripper targets (model coords)
function tbIKBody(bot,vals,targets){
  var dofs=['lift','clav','L1','L2','L3','R1','R2','R3'],lim=[[-0.045,0],[-1.57,1.57],[-1.05,1.05],[-0.79,0.79],[-1.31,0.61],[-1.05,1.05],[-0.79,0.79],[-1.31,0.61]],wt=[0.04,0.45,1,1,1,1,1,1],cap=[0.006,0.1,0.12,0.12,0.12,0.12,0.12,0.12];
  var sides=['L','R'].filter(function(s){return targets[s];}),m=sides.length*3,n=dofs.length,it,i,j,k,s;
  function tips(){tbUpdate(bot,vals);var o=[];sides.forEach(function(sd){var p=tbAt(bot.groups[bot.idx[sd+'4']].m,bot.tip[sd]);o.push(p[0],p[1],p[2]);});return o;}
  for(it=0;it<8;it++){
    var p=tips(),e=[],err=0; sides.forEach(function(sd,q){for(k=0;k<3;k++){var d=targets[sd][k]-p[q*3+k];e.push(d);err+=d*d;}});
    if(err<1e-8)break;
    var J=[]; for(j=0;j<n;j++){var keep=vals[dofs[j]]||0,h=j===0?1e-4:1e-3; vals[dofs[j]]=keep+h; var q2=tips(); vals[dofs[j]]=keep; var col=[]; for(i=0;i<m;i++)col.push((q2[i]-p[i])/h); J.push(col);}
    var A=[]; for(i=0;i<m;i++){A.push([]);for(k=0;k<m;k++){s=0;for(j=0;j<n;j++)s+=J[j][i]*wt[j]*J[j][k];A[i].push(s+(i===k?0.0012:0));} A[i].push(e[i]);}
    for(i=0;i<m;i++){var pv=i;for(k=i+1;k<m;k++)if(Math.abs(A[k][i])>Math.abs(A[pv][i]))pv=k; var tr=A[i];A[i]=A[pv];A[pv]=tr; if(Math.abs(A[i][i])<1e-12)continue; for(k=i+1;k<m;k++){var f=A[k][i]/A[i][i];for(j=i;j<=m;j++)A[k][j]-=f*A[i][j];}}
    var y=new Array(m); for(i=m-1;i>=0;i--){s=A[i][m];for(k=i+1;k<m;k++)s-=A[i][k]*y[k];y[i]=Math.abs(A[i][i])<1e-12?0:s/A[i][i];}
    for(j=0;j<n;j++){var d2=0;for(i=0;i<m;i++)d2+=J[j][i]*y[i]; d2=Math.max(-cap[j],Math.min(cap[j],d2*wt[j])); vals[dofs[j]]=Math.max(lim[j][0],Math.min(lim[j][1],(vals[dofs[j]]||0)+d2));}
  }
  tbUpdate(bot,vals);
}
// ---- self-collision ----
// Boxes fitted to the printed parts, in mm at rest: [group, min xyz, max xyz, 1 if it may touch its own arm].
// Only the left arm is listed; the right one is its mirror, as it is drawn.
var TB_BOX=[
  ['L1',107,90,12,145,136,57],   ['L2',106,124,-136,145,158,-102],   ['L2',121,124,-102,131,138,-68],
  ['L2',121,124,-68,131,138,-34],   ['L2',121,124,-34,131,138,0],   ['L2',106,109,0,145,138,34],
  ['L2',103,148,-134,148,193,-92,1],   ['L3',113,172,-91,158,197,-56],   ['L4',109,168,-68,162,201,-14],
  ['L4',146,175,-14,156,194,39],   ['L4',146,175,39,156,194,92],   ['L4',115,175,92,164,194,145],
  ['L4',119,168,126,158,201,175],   ['L4',87,161,175,158,208,223],   ['L5',51,166,212,123,214,249],
  ['L5',56,166,249,73,204,286],   ['L5',64,166,286,73,204,322],   ['L6',123,155,212,194,203,249],
  ['L6',173,165,249,190,203,286],   ['L6',173,165,286,181,203,322],   ['base',-89,-249,-80,91,-195,80],
  ['wBL',92,-268,-99,132,-180,-12],   ['wFL',92,-268,10,132,-180,98],   ['wBR',-131,-268,-99,-91,-180,-11],
  ['wFR',-131,-268,11,-91,-180,98],   ['base',-42,-202,-80,43,-158,-17],   ['base',-8,-158,-30,9,-115,-23],
  ['base',-8,-115,-30,9,-72,-23],   ['base',-8,-72,-30,9,-29,-23],   ['lift',-14,-139,-53,15,51,-7],
  ['clav',-119,51,3,-71,61,60],   ['clav',-71,51,-29,-23,59,28],   ['clav',-23,51,-41,25,80,19],
  ['clav',25,51,-29,73,59,28],   ['clav',73,51,3,121,61,60],   ['neck',-24,56,14,25,90,33],
  ['neck',-24,90,-16,25,124,33],   ['head',-66,123,-24,66,199,38],   ['head',-66,199,-24,66,275,38]
].filter(Boolean).map(function(b){return {g:b[0],c:[(b[1]+b[4])/2e3,(b[2]+b[5])/2e3,(b[3]+b[6])/2e3],h:[(b[4]-b[1])/2e3,(b[5]-b[2])/2e3,(b[6]-b[3])/2e3],arm:b[0].charAt(0)==='L',own:b[7]?1:0};});
function tbBoxAt(b,m,flip){ // placed in the model: centre, axes, half sizes, bounding radius
  var c=tbAt(m,b.c),f=flip?-1:1; return {c:[f*c[0],c[1],c[2]],u:[[f*m[0],m[4],m[8]],[f*m[1],m[5],m[9]],[f*m[2],m[6],m[10]]],h:b.h,r:Math.hypot(b.h[0],b.h[1],b.h[2]),b:b};
}
function tbBoxHit(a,b){ // separating axes; how far the two boxes overlap, in metres
  var d=[b.c[0]-a.c[0],b.c[1]-a.c[1],b.c[2]-a.c[2]],rr=a.r+b.r,best=1,i,j; if(d[0]*d[0]+d[1]*d[1]+d[2]*d[2]>=rr*rr)return 0;
  function apart(x,y,z){var l=Math.sqrt(x*x+y*y+z*z); if(l<1e-4)return false; var s=0,k,u; for(k=0;k<3;k++){u=a.u[k];s+=a.h[k]*Math.abs(u[0]*x+u[1]*y+u[2]*z);u=b.u[k];s+=b.h[k]*Math.abs(u[0]*x+u[1]*y+u[2]*z);}
    s=(s-Math.abs(d[0]*x+d[1]*y+d[2]*z))/l; if(s<=0)return true; if(s<best)best=s; return false;}
  for(i=0;i<3;i++)if(apart(a.u[i][0],a.u[i][1],a.u[i][2])||apart(b.u[i][0],b.u[i][1],b.u[i][2]))return 0;
  for(i=0;i<3;i++)for(j=0;j<3;j++){var p=a.u[i],q=b.u[j]; if(apart(p[1]*q[2]-p[2]*q[1],p[2]*q[0]-p[0]*q[2],p[0]*q[1]-p[1]*q[0]))return 0;}
  return best;
}
// Total overlap between the arms, the body, the head and the floor. Under 2 mm is a touch, not a hit.
function tbOverlap(bot,vals){
  var gs=bot.groups,ix=bot.idx,L=[],R=[],body=[],sum=0,slack=0.002,i,j;
  var add=function(a,b){var d=tbBoxHit(a,b)-slack; if(d>0)sum+=d;};
  tbUpdate(bot,{lift:vals.lift,clav:-(vals.clav||0),L1:-(vals.R1||0),L2:vals.R2,L3:vals.R3,L4:-(vals.R4||0),L5:vals.R5,L6:vals.R6});
  TB_BOX.forEach(function(b){if(b.arm)R.push(tbBoxAt(b,gs[ix[b.g]].m,true));});
  tbUpdate(bot,vals); TB_BOX.forEach(function(b){(b.arm?L:body).push(tbBoxAt(b,gs[ix[b.g]].m,false));});
  for(i=0;i<L.length;i++)for(j=0;j<R.length;j++)add(L[i],R[j]);
  [L,R].forEach(function(A){A.forEach(function(a){
    if(a.b.g==='L1')return; // the shoulder turns on the clavicle it is bolted to
    var low=bot.ymin-(a.c[1]-a.h[0]*Math.abs(a.u[0][1])-a.h[1]*Math.abs(a.u[1][1])-a.h[2]*Math.abs(a.u[2][1])); if(low>slack)sum+=low-slack;
    body.forEach(function(b){if(a.b.g!=='L2'||b.b.g!=='clav')add(a,b);});
    if(a.b.g!=='L2')A.forEach(function(b){if((b.b.g==='L1'||b.b.g==='L2')&&!b.b.own)add(a,b);});
  });});
  return sum;
}
var TB_FREE=1e-5;
// Walk from one pose to another and stop at the last pose that is clear. A pose that starts in contact may only get clearer.
function tbGuard(bot,from,vals){
  var keys=Object.keys(vals),to={},n=1,i,d,ok={},lim=Math.max(TB_FREE,tbOverlap(bot,from)),at=function(f){keys.forEach(function(k){var a=from[k]||0;vals[k]=a+(to[k]-a)*f;});return tbOverlap(bot,vals);};
  keys.forEach(function(k){to[k]=vals[k]||0; d=Math.abs(to[k]-(from[k]||0))/(k==='lift'||/^[LR][56]$/.test(k)?0.005:(/^[LR]7$/.test(k)?9:0.04)); n=Math.max(n,Math.ceil(d));});
  for(i=1;i<=n;i++)if(at(i/n)>lim){ var lo=(i-1)/n,hi=i/n,m; for(d=0;d<5;d++){m=(lo+hi)/2; if(at(m)>lim)hi=m; else lo=m;} at(lo); tbUpdate(bot,vals); return false; }
  at(1); tbUpdate(bot,vals); return true;
}
// Whole-body IK that slides along contacts: small steps toward the IK pose, pushed back out of any overlap. Returns true if it touched.
function tbIKSafe(bot,vals,targets,steps){
  var dofs=['lift','clav','L1','L2','L3','R1','R2','R3'],lim=[[-0.045,0],[-1.57,1.57],[-1.05,1.05],[-0.79,0.79],[-1.31,0.61],[-1.05,1.05],[-0.79,0.79],[-1.31,0.61]],wt=[0.002,0.3,1,1,1,1,1,1],hit=false,it,j,k;
  for(it=0;it<steps;it++){
    var from={},want={},big=0; for(k in vals)from[k]=want[k]=vals[k]; tbIKBody(bot,want,targets);
    dofs.forEach(function(q,i){big=Math.max(big,Math.abs((want[q]||0)-(from[q]||0))/(i?0.05:0.006));}); if(big<1e-3)break;
    dofs.forEach(function(q){vals[q]=(from[q]||0)+((want[q]||0)-(from[q]||0))/Math.max(1,big);});
    var start=tbOverlap(bot,from),o=tbOverlap(bot,vals); if(o<=TB_FREE)continue;
    hit=true;
    for(k=0;k<6&&o>TB_FREE;k++){ // down the overlap's slope, over every joint
      var g=[],s=0; for(j=0;j<8;j++){var keep=vals[dofs[j]]||0,h=j?1e-3:2e-4; vals[dofs[j]]=keep+h; g[j]=(tbOverlap(bot,vals)-o)/h; vals[dofs[j]]=keep; s+=g[j]*g[j]*wt[j];}
      if(s<1e-9)break; for(j=0;j<8;j++){var step=-(o+2e-4)*g[j]*wt[j]/s,c=j?0.06:0.006; vals[dofs[j]]=Math.max(lim[j][0],Math.min(lim[j][1],(vals[dofs[j]]||0)+Math.max(-c,Math.min(c,step))));}
      o=tbOverlap(bot,vals);
    }
    if(o>Math.max(TB_FREE,start)){ var end={}; for(k in vals)end[k]=vals[k]; tbGuard(bot,from,end); for(k in end)vals[k]=end[k]; } // could not slide: stop at the contact
  }
  tbUpdate(bot,vals); return hit;
}
