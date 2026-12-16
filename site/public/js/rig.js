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
// keep two gripper targets apart, and both out of the head: the one not being dragged gives way
function tbIKSpace(bot,vals,targets,held){
  var o=held==='L'?'R':'L',a=targets[held],b=targets[o],hc=[0,0.2+(vals.lift||0),0.0],i;
  var d=Math.hypot(a[0]-hc[0],a[1]-hc[1],a[2]-hc[2]); if(d<0.15&&d>1e-6){for(i=0;i<3;i++)a[i]=hc[i]+(a[i]-hc[i])/d*0.15;}
  if(b){d=Math.hypot(b[0]-a[0],b[1]-a[1],b[2]-a[2]); if(d<0.16){ if(d<1e-6){b[0]+=held==='L'?-0.16:0.16;} else for(i=0;i<3;i++)b[i]=a[i]+(b[i]-a[i])/d*0.16; } }
}
