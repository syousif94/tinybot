// WebGL renderer: camera, shaders, wireframe/metal/exploded views, point-splat room.
// ---- full-colour renderer (WebGL) ----
function m4mul(a,b){var o=new Float32Array(16);for(var c=0;c<4;c++)for(var r=0;r<4;r++)o[c*4+r]=a[r]*b[c*4]+a[4+r]*b[c*4+1]+a[8+r]*b[c*4+2]+a[12+r]*b[c*4+3];return o;}
function m4persp(fovy,asp,n,f){var t=1/Math.tan(fovy/2),o=new Float32Array(16);o[0]=t/asp;o[5]=t;o[10]=(f+n)/(n-f);o[11]=-1;o[14]=2*f*n/(n-f);return o;}
function m4from34(a){return new Float32Array([a[0],a[4],a[8],0,a[1],a[5],a[9],0,a[2],a[6],a[10],0,a[3],a[7],a[11],1]);}
function m4trs(x,y,z,sx,sy,sz,yaw){var c=Math.cos(yaw||0),s=Math.sin(yaw||0);return new Float32Array([c*sx,0,-s*sx,0, 0,sy,0,0, s*sz,0,c*sz,0, x,y,z,1]);}
function m4beam(a,b,th){ // unit box stretched from a to b, th thick
  var d=[b[0]-a[0],b[1]-a[1],b[2]-a[2]],L=Math.hypot(d[0],d[1],d[2])||1,y=[d[0]/L,d[1]/L,d[2]/L],r=Math.abs(y[1])>0.95?[1,0,0]:[0,1,0];
  var x=[r[1]*y[2]-r[2]*y[1],r[2]*y[0]-r[0]*y[2],r[0]*y[1]-r[1]*y[0]],xl=Math.hypot(x[0],x[1],x[2]); x=[x[0]/xl,x[1]/xl,x[2]/xl]; var z=[x[1]*y[2]-x[2]*y[1],x[2]*y[0]-x[0]*y[2],x[0]*y[1]-x[1]*y[0]];
  return new Float32Array([x[0]*th,x[1]*th,x[2]*th,0, d[0],d[1],d[2],0, z[0]*th,z[1]*th,z[2]*th,0, (a[0]+b[0])/2,(a[1]+b[1])/2,(a[2]+b[2])/2,1]);
}
function tbCam(cam,W,H){ // orbit camera -> basis, matrices, and screen<->world helpers
  var cp=Math.cos(cam.pitch),sp=Math.sin(cam.pitch),t=cam.target,eye=[t[0]+cam.dist*Math.sin(cam.yaw)*cp,t[1]+cam.dist*sp,t[2]+cam.dist*Math.cos(cam.yaw)*cp];
  var f=[t[0]-eye[0],t[1]-eye[1],t[2]-eye[2]],fl=Math.hypot(f[0],f[1],f[2]); f=[f[0]/fl,f[1]/fl,f[2]/fl];
  var r=[-f[2],0,f[0]],rl=Math.hypot(r[0],r[2]); r=[r[0]/rl,0,r[2]/rl];
  var u=[r[1]*f[2]-r[2]*f[1],r[2]*f[0]-r[0]*f[2],r[0]*f[1]-r[1]*f[0]];
  var view=new Float32Array([r[0],u[0],-f[0],0,r[1],u[1],-f[1],0,r[2],u[2],-f[2],0,-(r[0]*eye[0]+r[1]*eye[1]+r[2]*eye[2]),-(u[0]*eye[0]+u[1]*eye[1]+u[2]*eye[2]),f[0]*eye[0]+f[1]*eye[1]+f[2]*eye[2],1]);
  var th=Math.tan(0.3),asp=W/H,ox=cam.ox||0,oy=cam.oy||0,P=m4persp(0.6,asp,0.05,40); P[8]=-ox; P[9]=-oy;
  return {eye:eye,f:f,r:r,u:u,th:th,asp:asp,W:W,H:H,vp:m4mul(P,view),
    project:function(p){var d=[p[0]-eye[0],p[1]-eye[1],p[2]-eye[2]],z=d[0]*f[0]+d[1]*f[1]+d[2]*f[2]; if(z<0.05)return null; return [W/2+((d[0]*r[0]+d[1]*r[1]+d[2]*r[2])/(z*th*asp)+ox)*W/2,H/2-((d[0]*u[0]+d[1]*u[1]+d[2]*u[2])/(z*th)+oy)*H/2,z];},
    ray:function(x,y){var nx=(x/W*2-1-ox)*th*asp,ny=(1-y/H*2-oy)*th,d=[f[0]+r[0]*nx+u[0]*ny,f[1]+r[1]*nx+u[1]*ny,f[2]+r[2]*nx+u[2]*ny],l=Math.hypot(d[0],d[1],d[2]);return [d[0]/l,d[1]/l,d[2]/l];}};
}
function tbNormals(P,I){var N=new Float32Array(P.length),i;
  for(i=0;i<I.length;i+=3){var a=I[i]*3,b=I[i+1]*3,c=I[i+2]*3,ux=P[b]-P[a],uy=P[b+1]-P[a+1],uz=P[b+2]-P[a+2],vx=P[c]-P[a],vy=P[c+1]-P[a+1],vz=P[c+2]-P[a+2],nx=uy*vz-uz*vy,ny=uz*vx-ux*vz,nz=ux*vy-uy*vx;
    N[a]+=nx;N[a+1]+=ny;N[a+2]+=nz;N[b]+=nx;N[b+1]+=ny;N[b+2]+=nz;N[c]+=nx;N[c+1]+=ny;N[c+2]+=nz;}
  return N;}
function tbGLInit(cv,solid){
  var gl=cv.getContext('webgl',{antialias:true,alpha:false}); if(!gl)return null;
  var ext=gl.getExtension('OES_standard_derivatives');
  var vs='attribute vec3 aP;attribute vec3 aN;attribute vec3 aB;uniform mat4 uVP;uniform mat4 uM;varying vec3 vW;varying vec3 vN;varying vec3 vB;void main(){vec4 w=uM*vec4(aP,1.0);vW=w.xyz;vN=mat3(uM)*aN;vB=aB;gl_Position=uVP*w;}';
  var fs=(ext?'#extension GL_OES_standard_derivatives : enable\n#define DER 1\n':'')+'precision highp float;varying vec3 vW;varying vec3 vN;uniform vec3 uCol;uniform vec3 uEye;uniform vec3 uBg;uniform vec3 uCenter;uniform float uMode;uniform float uAlpha;uniform float uSmooth;varying vec3 vB;uniform float uWire;uniform float uVox;uniform float uGhost;uniform float uFl;uniform float uLw;uniform float uMetal;uniform float uTone;uniform vec3 uLine;uniform vec3 uWbg;uniform vec3 uVbg;'+
   'void main(){ if(uMode>1.5){gl_FragColor=vec4(uCol,uAlpha);return;} vec3 V=normalize(uEye-vW); vec3 sn=normalize(vN); if(dot(sn,V)<0.0)sn=-sn; vec3 N=sn;\n'+
   '#ifdef DER\n vec3 fl=normalize(cross(dFdx(vW),dFdy(vW))); if(dot(fl,V)<0.0)fl=-fl; N=(uSmooth>0.5&&dot(sn,fl)>0.72)?sn:fl;\n#endif\n'+
   ' vec3 L=normalize(vec3(0.45,0.85,0.35)); float d=max(dot(N,L),0.0); float fill=max(dot(N,normalize(vec3(-0.6,0.3,-0.5))),0.0); float hemi=0.5+0.5*N.y; vec3 col=max(uCol,vec3(0.012));\n'+
   '#ifdef DER\n if(uMode>0.5){vec2 g=vW.xz/0.25; vec2 a=abs(fract(g-0.5)-0.5)/fwidth(g); float line=1.0-min(min(a.x,a.y),1.0); col=mix(col,col*0.86,line*0.8);}\n#endif\n'+
   ' vec3 lit=col*(0.32+0.25*hemi+0.78*d+0.18*fill); lit+=pow(max(dot(reflect(-L,N),V),0.0),24.0)*0.10*(1.0-uMode);'+
   ' if(uMetal>0.5){vec3 Rf=reflect(-V,N); float en=smoothstep(-0.3,0.9,Rf.y+0.25*sin(Rf.x*5.0+Rf.z*3.0)); lit=mix(vec3(0.14,0.15,0.17),vec3(0.86,0.88,0.92),en)*(0.55+0.45*d)+pow(max(dot(reflect(-L,N),V),0.0),48.0)*0.6;}'+
   ' vec3 o=pow(lit,vec3(1.0/2.2)); float fog=smoothstep(3.2,8.0,length(vW.xz-uCenter.xz)); vec3 solid=mix(o,uBg,fog); if(uMode>0.5)solid=mix(uBg,solid,uFl);\n'+
   '#ifdef DER\n float e=min(vB.x,min(vB.y,vB.z)); float fw=fwidth(e); float line=1.0-smoothstep(fw*0.5*uLw,fw*1.5*uLw,e); line=max(line,uSmooth*0.85*smoothstep(0.82,0.94,1.0-abs(dot(sn,V))));'+
   ' if(uMode>0.5){vec2 g2=vW.xz/0.25; vec2 a2=abs(fract(g2-0.5)-0.5)/fwidth(g2); line=(1.0-min(min(a2.x,a2.y),1.0))*0.2*uFl;}'+
   ' vec3 wc=mix(uMode>0.5?uWbg:uWbg*(1.0-uTone*(1.0-0.6*d-0.4*hemi)),uLine,line*(1.0-fog)); float k=clamp(uWire*2.2-vW.y*1.1-fog*0.2,0.0,1.0); k=k*k*(3.0-2.0*k); if(uGhost>0.5&&line<0.35)discard; vec3 outc=mix(solid,wc,k);'+
   ' if(uVox>0.001){ float s=0.04; vec3 p=vW/s+vec3(0.5,0.0,0.5); vec3 c=floor(p); vec3 f=fract(p); vec3 an=abs(fl); vec2 q=an.y>an.x&&an.y>an.z?f.xz:(an.x>an.z?f.yz:f.xy); float sh=an.y>an.x&&an.y>an.z?1.0:(an.x>an.z?0.72:0.52);'+
   ' float edge=step(0.09,min(min(q.x,q.y),min(1.0-q.x,1.0-q.y))); float dd=clamp((length((c+0.5)*s-uEye)-4.4)/4.6,0.0,1.0);'+
   ' vec3 pal=dd<0.33?mix(vec3(1.0,0.93,0.35),vec3(1.0,0.42,0.2),dd/0.33):(dd<0.66?mix(vec3(1.0,0.42,0.2),vec3(0.72,0.16,0.62),(dd-0.33)/0.33):mix(vec3(0.72,0.16,0.62),vec3(0.14,0.2,0.85),(dd-0.66)/0.34));'+
   ' float h=fract(sin(dot(c,vec3(12.9898,78.233,37.719)))*43758.5453); vec3 vc=pal*sh*(0.86+0.14*h)*(0.35+0.65*edge); if(uMode>0.5)vc*=0.16; vc=mix(vc,uVbg,fog);'+
   ' float kv=clamp(uVox*2.2-vW.y*1.1-fog*0.2,0.0,1.0); kv=kv*kv*(3.0-2.0*kv); outc=mix(outc,vc,kv); }'+
   ' gl_FragColor=vec4(outc,1.0);\n#else\n gl_FragColor=vec4(solid,1.0);\n#endif\n}';
  function sh(t,src){var s=gl.createShader(t);gl.shaderSource(s,src);gl.compileShader(s);if(!gl.getShaderParameter(s,gl.COMPILE_STATUS))console.error(gl.getShaderInfoLog(s));return s;}
  var pr=gl.createProgram();gl.attachShader(pr,sh(gl.VERTEX_SHADER,vs));gl.attachShader(pr,sh(gl.FRAGMENT_SHADER,fs));gl.bindAttribLocation(pr,0,'aP');gl.bindAttribLocation(pr,1,'aN');gl.bindAttribLocation(pr,2,'aB');gl.linkProgram(pr);
  if(!gl.getProgramParameter(pr,gl.LINK_STATUS)){console.error(gl.getProgramInfoLog(pr));return null;}
  var U={};['uVP','uM','uCol','uEye','uBg','uCenter','uMode','uAlpha','uSmooth','uWire','uVox','uGhost','uFl','uLw','uTone','uMetal','uLine','uWbg','uVbg'].forEach(function(n){U[n]=gl.getUniformLocation(pr,n);});
  function mesh(P,I){ // unshared vertices, with edge flags so the shader can draw only creases and borders
    var N=tbNormals(P,I),nt=I.length/3,FN=new Float32Array(nt*3),em={},t,k,a,b,c;
    for(t=0;t<nt;t++){a=I[t*3]*3;b=I[t*3+1]*3;c=I[t*3+2]*3;var ux=P[b]-P[a],uy=P[b+1]-P[a+1],uz=P[b+2]-P[a+2],vx=P[c]-P[a],vy=P[c+1]-P[a+1],vz=P[c+2]-P[a+2],nx=uy*vz-uz*vy,ny=uz*vx-ux*vz,nz=ux*vy-uy*vx,l=Math.hypot(nx,ny,nz)||1;
      FN[t*3]=nx/l;FN[t*3+1]=ny/l;FN[t*3+2]=nz/l;
      for(k=0;k<3;k++){var p=I[t*3+k],q=I[t*3+(k+1)%3],key=p<q?p*65536+q:q*65536+p,r=em[key]; if(r===undefined)em[key]=[t,-1]; else r[1]=t;}}
    function hidden(p,q){var r=em[p<q?p*65536+q:q*65536+p]; if(r[1]<0)return 0; var i=r[0]*3,j=r[1]*3; return FN[i]*FN[j]+FN[i+1]*FN[j+1]+FN[i+2]*FN[j+2]>0.88?1:0;}
    var VP=new Float32Array(nt*9),VN=new Float32Array(nt*9),VB=new Uint8Array(nt*9);
    for(t=0;t<nt;t++){a=I[t*3];b=I[t*3+1];c=I[t*3+2];var ha=hidden(b,c),hb=hidden(c,a),hc=hidden(a,b),vs3=[a,b,c],fl=[[1,hb,hc],[ha,1,hc],[ha,hb,1]];
      for(k=0;k<3;k++){var o9=t*9+k*3,s3=vs3[k]*3; VP[o9]=P[s3];VP[o9+1]=P[s3+1];VP[o9+2]=P[s3+2]; VN[o9]=N[s3];VN[o9+1]=N[s3+1];VN[o9+2]=N[s3+2]; VB[o9]=fl[k][0]*255;VB[o9+1]=fl[k][1]*255;VB[o9+2]=fl[k][2]*255;}}
    var o={n:nt*3}; o.p=gl.createBuffer();gl.bindBuffer(gl.ARRAY_BUFFER,o.p);gl.bufferData(gl.ARRAY_BUFFER,VP,gl.STATIC_DRAW);
    o.nb=gl.createBuffer();gl.bindBuffer(gl.ARRAY_BUFFER,o.nb);gl.bufferData(gl.ARRAY_BUFFER,VN,gl.STATIC_DRAW);
    o.bb=gl.createBuffer();gl.bindBuffer(gl.ARRAY_BUFFER,o.bb);gl.bufferData(gl.ARRAY_BUFFER,VB,gl.STATIC_DRAW);return o;}
  var meshes=solid.meshes.map(function(m){var q=tbB64(m.v,true),P=new Float32Array(q.length),k;for(k=0;k<q.length;k++)P[k]=q[k]*solid.unit;
    var bin=atob(m.i),I=new Uint16Array(bin.length>>1);for(k=0;k<I.length;k++)I[k]=(bin.charCodeAt(2*k+1)<<8)|bin.charCodeAt(2*k);return mesh(P,I);});
  // primitives: unit box centred on origin; unit cylinder radius 1, y 0..1
  var bp=[],bi=[],fcs=[[[-1,-1,1],[1,-1,1],[1,1,1],[-1,1,1]],[[1,-1,-1],[-1,-1,-1],[-1,1,-1],[1,1,-1]],[[1,-1,1],[1,-1,-1],[1,1,-1],[1,1,1]],[[-1,-1,-1],[-1,-1,1],[-1,1,1],[-1,1,-1]],[[-1,1,1],[1,1,1],[1,1,-1],[-1,1,-1]],[[-1,-1,-1],[1,-1,-1],[1,-1,1],[-1,-1,1]]];
  var cidx={}; fcs.forEach(function(f){var q=f.map(function(v){var key=v.join(','); if(cidx[key]===undefined){cidx[key]=bp.length/3;bp.push(v[0]*0.5,v[1]*0.5,v[2]*0.5);} return cidx[key];});bi.push(q[0],q[1],q[2],q[0],q[2],q[3]);});
  var cp=[],ci=[],n=28,i;for(i=0;i<n;i++){var a=i/n*6.2832;cp.push(Math.cos(a),0,Math.sin(a),Math.cos(a),1,Math.sin(a));}
  for(i=0;i<n;i++){var j=(i+1)%n;ci.push(i*2,i*2+1,j*2+1,i*2,j*2+1,j*2);}
  var b0=cp.length/3; cp.push(0,1,0);for(i=0;i<n;i++)ci.push(b0,((i+1)%n)*2+1,i*2+1);
  var svs='attribute vec3 aP;attribute vec4 aC;uniform mat4 uVP;uniform float uPx;uniform float uEnv;varying vec4 vC;void main(){vec4 c=uVP*vec4(aP,1.0);gl_Position=c;float rv=clamp((uEnv*7.5-length(aP.xz))*1.4,0.0,1.0);gl_PointSize=uPx*(0.6+aC.a*0.8)/c.w*rv;vC=vec4(aC.rgb,rv);}';
  var sfs='precision mediump float;varying vec4 vC;void main(){vec2 d=gl_PointCoord*2.0-1.0;float r=dot(d,d);if(r>1.0)discard;float a=exp(-r*2.2);float h=fract(sin(dot(gl_FragCoord.xy,vec2(12.9898,78.233)))*43758.5453);if(a*vC.a<0.3+h*0.35)discard;gl_FragColor=vec4(vC.rgb*(1.0-0.12*r),1.0);}';
  var sp=gl.createProgram();gl.attachShader(sp,sh(gl.VERTEX_SHADER,svs));gl.attachShader(sp,sh(gl.FRAGMENT_SHADER,sfs));gl.bindAttribLocation(sp,0,'aP');gl.bindAttribLocation(sp,1,'aC');gl.linkProgram(sp);
  var SU={uVP:gl.getUniformLocation(sp,'uVP'),uPx:gl.getUniformLocation(sp,'uPx'),uEnv:gl.getUniformLocation(sp,'uEnv')};
  return {gl:gl,pr:pr,U:U,sp:sp,SU:SU,meshes:meshes,inst:solid.inst,box:mesh(new Float32Array(bp),new Uint16Array(bi)),cyl:mesh(new Float32Array(cp),new Uint16Array(ci)),tmp:new Float64Array(12),tmp2:new Float64Array(12),tmp3:new Float64Array(12)};
}
function tbSrgb(h){return [parseInt(h.substr(1,2),16),parseInt(h.substr(3,2),16),parseInt(h.substr(5,2),16)].map(function(v){return Math.pow(v/255,2.2);});}
// world: {boxes:[{x,y,z,sx,sy,sz,col,yaw}], cyls:[{x,y,z,r,h,col}], shadows:[{x,z,sx,sz,round}]}  robot: {px,pz,heading}
function tbGroupJoint(id){ // which joint a part belongs to
  if(id==='head'||id==='neck'||id==='lift'||id==='clav')return id; var s=id.charAt(0),n=id.charAt(1); if(s!=='L'&&s!=='R')return null;
  return n==='0'?'clav':(n>='5'?s+'g':id);
}
var TB_HL=[1.0,0.53,0.0];
var TB_ASM={base:{off:[0,0,0],k:[0.45,1.6,0.3]},spine:{off:[0,0.035,0],k:[0,0.45,0]},clav:{off:[0,0.09,0],k:[1,1.3,0.5]},head:{off:[0,0.15,0],k:[0,0.3,2.2]},armL:{off:[0.16,0.07,-0.01],k:[0.8,0.5,0.45]},armR:{off:[-0.16,0.07,-0.01],k:[0.8,0.5,0.45]},gripL:{off:[0.16,0.07,0.1],k:[1.1,0.5,0.4]},gripR:{off:[-0.16,0.07,0.1],k:[1.1,0.5,0.4]}},TB_E=['base','spine','clav','head','armL','armR','gripL','gripR'];
function tbPartOf(e){return e.charAt(e.length-1)==='L'||e.charAt(e.length-1)==='R'?e.slice(0,-1):e;}
// procedural splat room: floor, rug, two walls, window, and every piece of furniture, sampled as coloured points with baked light
function tbSplatGen(boxes,cyls,half){
  var P=[],C=[],seed=7;
  function rnd(){seed=(seed*1664525+1013904223)>>>0;return seed/4294967296;}
  function hash(a,b){var h=Math.sin(a*127.1+b*311.7)*43758.5453;return h-Math.floor(h);}
  function put(x,y,z,r,g,b,s){var j=0.94+rnd()*0.12;P.push(x,y,z);C.push(Math.min(255,r*j*255),Math.min(255,g*j*255),Math.min(255,b*j*255),s*255);}
  function shade(x,z){var k=1; boxes.forEach(function(q){ if(q.y-q.sy/2>0.25||q.sx<0.1)return; var dx=Math.max(0,Math.abs(x-q.x)-q.sx/2),dz=Math.max(0,Math.abs(z-q.z)-q.sz/2),d=Math.hypot(dx,dz); if(d<0.16)k=Math.min(k,0.62+0.38*d/0.16); });
    boxes.forEach(function(q){ if(q.y+q.sy/2<0.3||q.sx<0.2||q.sz<0.2)return; var dx=Math.max(0,Math.abs(x-q.x-0.05)-q.sx/2),dz=Math.max(0,Math.abs(z-q.z+0.04)-q.sz/2),d=Math.hypot(dx,dz); if(d<0.1)k=Math.min(k,0.74+0.26*d/0.1); }); return k;}
  var x,z,y,st=0.0105,x0=-3.05,x1=3.5,z0=-3.05,z1=3.7;
  for(x=x0;x<x1;x+=st)for(z=z0;z<z1;z+=st){var px=x+(rnd()-0.5)*st,pz=z+(rnd()-0.5)*st,rug=Math.abs(px)<1.25&&pz>-0.85&&pz<0.75,r,gg,b;
    if(rug){var edge=Math.min(1.25-Math.abs(px),pz+0.85,0.75-pz),w=hash(Math.floor(px*90),Math.floor(pz*90)); if(edge<0.06){r=0.86;gg=0.84;b=0.78;}else if(edge<0.1){r=0.2;gg=0.28;b=0.42;}else{r=0.33+0.05*w;gg=0.43+0.05*w;b=0.56+0.05*w;}}
    else{var pl=Math.floor(px/0.14),row=Math.floor((pz+pl*0.37)/0.9),t=hash(pl,row),gr=hash(Math.floor(px*400),pl)*0.05,seam=(px/0.14-pl<0.035)?0.78:1; r=(0.62+0.14*t+gr)*seam;gg=(0.47+0.11*t+gr)*seam;b=(0.33+0.08*t+gr)*seam;}
    var ao=Math.min(1,0.72+0.28*Math.min(px-x0,pz-z0)/0.5),k=shade(px,pz)*ao,sun=(px>-1.9&&px<-0.2&&pz>-2.6+0.5*(px+1.9)&&pz<-1.5+0.5*(px+1.9)&&!rug)?1.22:1; put(px,rug?0.01:0.004,pz,r*k*sun,gg*k*sun,b*k*sun,0.5);}
  var ws=0.011; // back wall (z=z0) with a window, left wall (x=x0) with a picture
  for(x=x0;x<x1;x+=ws)for(y=0;y<1.7;y+=ws){var wx=x+(rnd()-0.5)*ws,wy=y+(rnd()-0.5)*ws,ao2=Math.min(1,0.78+0.22*Math.min(wy,wx-x0)/0.4),win=wx>-1.7&&wx<-0.3&&wy>0.75&&wy<1.5,fr=win&&(wx<-1.64||wx>-0.36||wy<0.81||wy>1.44||Math.abs(wx+1.0)<0.025);
    if(wy<0.09)put(wx,wy,z0,0.86*ao2,0.86*ao2,0.84*ao2,0.5); else if(fr)put(wx,wy,z0+0.01,0.95,0.95,0.94,0.5); else if(win){var sk=0.75+0.25*(wy-0.75)/0.75;put(wx,wy,z0,0.62*sk+0.2,0.78*sk+0.14,0.95,0.5);} else put(wx,wy,z0,0.9*ao2,0.89*ao2,0.86*ao2,0.5);}
  for(z=z0;z<z1;z+=ws)for(y=0;y<1.7;y+=ws){var wz=z+(rnd()-0.5)*ws,wy2=y+(rnd()-0.5)*ws,ao3=Math.min(1,0.74+0.26*Math.min(wy2,wz-z0)/0.4),pic=wz>1.6&&wz<2.5&&wy2>0.95&&wy2<1.5;
    if(wy2<0.09)put(x0,wy2,wz,0.8*ao3,0.8*ao3,0.78*ao3,0.5); else if(pic){var pe=Math.min(wz-1.6,2.5-wz,wy2-0.95,1.5-wy2); if(pe<0.035)put(x0+0.012,wy2,wz,0.13,0.13,0.14,0.5); else {var u=(wz-1.6)/0.9,v=(wy2-0.95)/0.55,c1=Math.hypot(u-0.35,v-0.55)<0.22; put(x0+0.01,wy2,wz,c1?0.95:0.93,c1?0.45:0.9,c1?0.2:0.84,0.5);} } else put(x0,wy2,wz,0.8*ao3,0.82*ao3,0.8*ao3,0.5);}
  // furniture: sample each face of each box
  var fs2=0.0085,L=[0.45,0.85,0.35],ll=Math.hypot(L[0],L[1],L[2]);
  boxes.forEach(function(q){var hx=q.sx/2,hy=q.sy/2,hz=q.sz/2,faces=[[0,1,0],[0,-1,0],[1,0,0],[-1,0,0],[0,0,1],[0,0,-1]];
    faces.forEach(function(n){ if(n[1]<0&&q.y-hy<0.02)return; var lit=0.5+0.5*Math.max(0,(n[0]*L[0]+n[1]*L[1]+n[2]*L[2])/ll)+(n[1]>0?0.12:0),ua=n[0]?[0,0,1]:[1,0,0],va=n[1]?[0,0,1]:[0,1,0]; if(n[1])ua=[1,0,0];
      var ue=Math.abs(ua[0]*hx+ua[2]*hz)||hx,ve=Math.abs(va[1]*hy+va[2]*hz),a,bb;
      for(a=-ue;a<ue;a+=fs2)for(bb=-ve;bb<ve;bb+=fs2){var aa=a+(rnd()-0.5)*fs2,b2=bb+(rnd()-0.5)*fs2,X=q.x+n[0]*hx+ua[0]*aa+va[0]*b2,Y=q.y+n[1]*hy+va[1]*b2,Z=q.z+n[2]*hz+ua[2]*aa+va[2]*b2,gr2=0.97+0.06*hash(Math.floor(aa*60),Math.floor(b2*7)),occ=n[1]?1:Math.min(1,0.8+0.2*(Y/0.25));
        put(X,Y,Z,Math.pow(q.col[0],0.4545)*lit*gr2*occ,Math.pow(q.col[1],0.4545)*lit*gr2*occ,Math.pow(q.col[2],0.4545)*lit*gr2*occ,0.42);}
    });});
  cyls.forEach(function(c){var n=Math.floor(6.2832*c.r*c.h/(fs2*fs2))+Math.floor(3.1416*c.r*c.r/(fs2*fs2));for(var i=0;i<n;i++){var a=rnd()*6.2832,top=rnd()<c.r/(c.r+2*c.h),rr=top?c.r*Math.sqrt(rnd()):c.r,lit=top?1.05:0.62+0.45*Math.max(0,(Math.cos(a)*L[0]+Math.sin(a)*L[2])/ll);
    put(c.x+Math.cos(a)*rr,top?c.y+c.h:c.y+rnd()*c.h,c.z+Math.sin(a)*rr,Math.pow(c.col[0],0.4545)*lit,Math.pow(c.col[1],0.4545)*lit,Math.pow(c.col[2],0.4545)*lit,0.42);}});
  // a plant in the back right corner
  for(var i=0;i<26000;i++){var a2=rnd()*6.2832,h2=rnd(); if(i<7000){put(2.75+Math.cos(a2)*0.17*(0.8+0.2*h2),h2*0.34,-2.55+Math.sin(a2)*0.17*(0.8+0.2*h2),0.78*(0.7+0.3*Math.cos(a2-0.6)),0.42*(0.7+0.3*Math.cos(a2-0.6)),0.3,0.5);}
    else{var u2=rnd()*2-1,ph=rnd()*6.2832,rad=0.42*Math.pow(rnd(),0.4),sq=Math.sqrt(1-u2*u2),lf=0.55+0.45*rnd(),up=0.6+0.4*(u2*0.5+0.5); put(2.75+rad*sq*Math.cos(ph),0.85+rad*u2*0.9,-2.55+rad*sq*Math.sin(ph),0.16*lf*up,(0.42+0.2*rnd())*lf*up,0.2*lf*up,0.75);}}
  return {p:new Float32Array(P),c:new Uint8Array(C),n:P.length/3};
}
function tbSplatInit(R,boxes,cyls){var gl=R.gl,s=tbSplatGen(boxes,cyls);R.sn=s.n;R.spb=gl.createBuffer();gl.bindBuffer(gl.ARRAY_BUFFER,R.spb);gl.bufferData(gl.ARRAY_BUFFER,s.p,gl.STATIC_DRAW);R.scb=gl.createBuffer();gl.bindBuffer(gl.ARRAY_BUFFER,R.scb);gl.bufferData(gl.ARRAY_BUFFER,s.c,gl.STATIC_DRAW);}
// robots: [{px,pz,heading,vals,ghost,line}]; the first is the pickable one. fx: {wire,vox,env,items}
function tbGLFrame(R,bot,cam,robots,world,hl,pick,fx){
  fx=fx||{}; var wire=fx.wire||0,vox=fx.vox||0,env=fx.env||0;
  var gl=R.gl,U=R.U,bg=[0.96,0.96,0.97],wbg=fx.wbg||[1,1,1],vbg=[0.035,0.04,0.055],wl=fx.wl||[0.07,0.07,0.08],ex=fx.ex||0,bw=gl.drawingBufferWidth,bh=gl.drawingBufferHeight;
  function ks(v){v=Math.max(0,Math.min(1,v*2.2-0.2));return v*v*(3-2*v);}
  var kw=ks(wire),kv=ks(vox),sky=[0,0,0],i; for(i=0;i<3;i++){sky[i]=bg[i]+(wbg[i]-bg[i])*kw; sky[i]+=(vbg[i]-sky[i])*kv;}
  if(pick){
    if(!R.fb||R.fbw!==bw||R.fbh!==bh){ if(!R.fb){R.fb=gl.createFramebuffer();R.fbt=gl.createTexture();R.fbd=gl.createRenderbuffer();}
      R.fbw=bw;R.fbh=bh; gl.bindTexture(gl.TEXTURE_2D,R.fbt); gl.texImage2D(gl.TEXTURE_2D,0,gl.RGBA,bw,bh,0,gl.RGBA,gl.UNSIGNED_BYTE,null); gl.texParameteri(gl.TEXTURE_2D,gl.TEXTURE_MIN_FILTER,gl.NEAREST); gl.texParameteri(gl.TEXTURE_2D,gl.TEXTURE_MAG_FILTER,gl.NEAREST);
      gl.bindRenderbuffer(gl.RENDERBUFFER,R.fbd); gl.renderbufferStorage(gl.RENDERBUFFER,gl.DEPTH_COMPONENT16,bw,bh);
      gl.bindFramebuffer(gl.FRAMEBUFFER,R.fb); gl.framebufferTexture2D(gl.FRAMEBUFFER,gl.COLOR_ATTACHMENT0,gl.TEXTURE_2D,R.fbt,0); gl.framebufferRenderbuffer(gl.FRAMEBUFFER,gl.DEPTH_ATTACHMENT,gl.RENDERBUFFER,R.fbd); }
    gl.bindFramebuffer(gl.FRAMEBUFFER,R.fb);
  }
  var tg=fx.target;
  if(tg){ bw=tg.w;bh=tg.h; if(!R.tfb||R.tfw!==bw||R.tfh!==bh){ if(!R.tfb){R.tfb=gl.createFramebuffer();R.tft=gl.createTexture();R.tfd=gl.createRenderbuffer();}
      R.tfw=bw;R.tfh=bh; gl.bindTexture(gl.TEXTURE_2D,R.tft); gl.texImage2D(gl.TEXTURE_2D,0,gl.RGBA,bw,bh,0,gl.RGBA,gl.UNSIGNED_BYTE,null); gl.texParameteri(gl.TEXTURE_2D,gl.TEXTURE_MIN_FILTER,gl.NEAREST); gl.texParameteri(gl.TEXTURE_2D,gl.TEXTURE_MAG_FILTER,gl.NEAREST);
      gl.bindRenderbuffer(gl.RENDERBUFFER,R.tfd); gl.renderbufferStorage(gl.RENDERBUFFER,gl.DEPTH_COMPONENT16,bw,bh);
      gl.bindFramebuffer(gl.FRAMEBUFFER,R.tfb); gl.framebufferTexture2D(gl.FRAMEBUFFER,gl.COLOR_ATTACHMENT0,gl.TEXTURE_2D,R.tft,0); gl.framebufferRenderbuffer(gl.FRAMEBUFFER,gl.DEPTH_ATTACHMENT,gl.RENDERBUFFER,R.tfd); }
    gl.bindFramebuffer(gl.FRAMEBUFFER,R.tfb); }
  gl.viewport(0,0,bw,bh); if(pick||tg)gl.clearColor(0,0,0,0); else gl.clearColor(sky[0],sky[1],sky[2],1); gl.clear(gl.COLOR_BUFFER_BIT|gl.DEPTH_BUFFER_BIT); gl.enable(gl.DEPTH_TEST); gl.disable(gl.CULL_FACE);
  var envOn=!pick&&env>0.01&&R.spb&&kv<0.98;
  if(envOn){ gl.useProgram(R.sp); gl.uniformMatrix4fv(R.SU.uVP,false,cam.vp); gl.uniform1f(R.SU.uPx,0.021*bh/(2*cam.th)); gl.uniform1f(R.SU.uEnv,env*(1-kv));
    gl.bindBuffer(gl.ARRAY_BUFFER,R.spb);gl.enableVertexAttribArray(0);gl.vertexAttribPointer(0,3,gl.FLOAT,false,0,0);gl.bindBuffer(gl.ARRAY_BUFFER,R.scb);gl.enableVertexAttribArray(1);gl.vertexAttribPointer(1,4,gl.UNSIGNED_BYTE,true,0,0);gl.disableVertexAttribArray(2);
    gl.drawArrays(gl.POINTS,0,R.sn); }
  gl.useProgram(R.pr); gl.uniformMatrix4fv(U.uVP,false,cam.vp); gl.uniform3fv(U.uEye,cam.eye); gl.uniform3fv(U.uBg,bg); gl.uniform3f(U.uCenter,fx.cx||0,0,fx.cz||0); gl.uniform1f(U.uAlpha,1); gl.uniform1f(U.uWire,pick?0:wire); gl.uniform1f(U.uVox,pick?0:vox); gl.uniform1f(U.uGhost,0); gl.uniform1f(U.uFl,fx.floor==null?1:fx.floor); gl.uniform1f(U.uLw,fx.lw||1); gl.uniform1f(U.uTone,fx.tone||0); gl.uniform3fv(U.uWbg,wbg); gl.uniform3fv(U.uVbg,vbg); gl.uniform3fv(U.uLine,wl);
  function draw(m,M,col,mode,smooth,line,metal){gl.uniform1f(U.uMetal,metal?1:0);gl.uniformMatrix4fv(U.uM,false,M);gl.uniform3fv(U.uCol,col);gl.uniform1f(U.uMode,mode);gl.uniform1f(U.uSmooth,smooth);gl.uniform3fv(U.uLine,line||wl);
    gl.bindBuffer(gl.ARRAY_BUFFER,m.p);gl.enableVertexAttribArray(0);gl.vertexAttribPointer(0,3,gl.FLOAT,false,0,0);gl.bindBuffer(gl.ARRAY_BUFFER,m.nb);gl.enableVertexAttribArray(1);gl.vertexAttribPointer(1,3,gl.FLOAT,false,0,0);
    gl.bindBuffer(gl.ARRAY_BUFFER,m.bb);gl.enableVertexAttribArray(2);gl.vertexAttribPointer(2,3,gl.UNSIGNED_BYTE,true,0,0);gl.drawArrays(gl.TRIANGLES,0,m.n);}
  var pm=pick?2:0, zero=[0,0,0], items=fx.items;
  if(!pick&&!tg){
  var fe=envOn?Math.max(0,Math.min(1,env*2-0.6)):0; draw(R.box,m4trs(fx.cx||0,-0.012,fx.cz||0,22,0.02,22),[0.93+(0.27-0.93)*fe,0.93+(0.18-0.93)*fe,0.94+(0.11-0.94)*fe],1,0);
  gl.enable(gl.BLEND);gl.blendFunc(gl.SRC_ALPHA,gl.ONE_MINUS_SRC_ALPHA);gl.depthMask(false);gl.uniform1f(U.uAlpha,0.13*(1-Math.max(kw,kv)));
  robots.forEach(function(rb){draw(R.cyl,m4trs(rb.px,0.012,rb.pz,0.2,0.001,0.2),[0.05,0.06,0.1],2,0);});
  gl.depthMask(true);gl.disable(gl.BLEND);gl.uniform1f(U.uAlpha,1);
  }
  if(items||pick){
  world.boxes.forEach(function(b){draw(R.box,b.M||m4trs(b.x,b.y,b.z,b.sx,b.sy,b.sz,b.yaw),pick?zero:b.col,pm,0);});
  world.cyls.forEach(function(c){draw(R.cyl,m4trs(c.x,c.y,c.z,c.r,c.h,c.r),pick?zero:c.col,pm,1);});
  }
  var gs=bot.groups,idx=bot.idx,root=null,PE={},mf=fx.mfade||0;
  if(!R.asm){R.asm={};TB_E.forEach(function(id){var n=0,c=[0,0,0];R.inst.forEach(function(q){if(q.e===id){n++;c[0]+=q.p[0];c[1]+=q.p[1];c[2]+=q.p[2];}});R.asm[id]=[c[0]/n,c[1]/n,c[2]/n];});}
  if(ex>0.001)TB_E.forEach(function(id){var q=TB_ASM[id],ca=R.asm[id],a=((fx.spin||{})[tbPartOf(id)]||0)*ex,c=Math.cos(a),s=Math.sin(a),cx=ca[0],cz=ca[2]; PE[id]=[c,0,s,q.off[0]*ex+cx-(c*cx+s*cz), 0,1,0,q.off[1]*ex, -s,0,c,q.off[2]*ex+cz-(-s*cx+c*cz)];});
  if(!R.mr){R.mr={};gs.forEach(function(q){if(q.id.charAt(0)==='L')R.mr[q.id]=new Float64Array(12);});}
  function inst(it,gm,rt,gid,eid,robot,me){ // one mesh instance: exploded offset, colours, highlight, motor fade
    var arm=gid.charAt(0)==='L'||gid.charAt(0)==='R',col=it.c,ln=null,gh=false,metal=false,pa=fx.paint;
    if(me&&pa&&!pick&&!it.mo&&it.c[0]>0.12&&it.c[0]<0.6&&Math.abs(it.c[0]-it.c[2])<0.1){ if(pa.mode==='silver'){col=[0.7,0.72,0.75];metal=true;} else if(pa.mode==='mix'){col=pa.mix[(R.inst.indexOf(it)*7+pa.seed)%pa.mix.length];} else if(pa.col)col=pa.col; }
    var c0=col;
    if(me&&PE[it.e]){var t3=R.tmp3,ca2=R.asm[it.e],kk=TB_ASM[it.e].k,dx=(it.p[0]-ca2[0])*kk[0]*ex,dy=(it.p[1]-ca2[1])*kk[1]*ex,dz=(it.p[2]-ca2[2])*kk[2]*ex; tbMul(rt,PE[it.e],t3);
      t3[3]+=t3[0]*dx+t3[1]*dy+t3[2]*dz; t3[7]+=t3[4]*dx+t3[5]*dy+t3[6]*dz; t3[11]+=t3[8]*dx+t3[9]*dy+t3[10]*dz; tbMul(t3,gm,R.tmp);} else tbMul(rt,gm,R.tmp); tbMul(R.tmp,it.x,R.tmp2);
    if(pick)col=me?[(idx[gid]+1)/255,(TB_E.indexOf(eid)+1)/255,0]:zero;
    else {
      if(hl&&me&&hl.part){ var pe=tbPartOf(eid); if(pe===hl.part||pe===hl.partHover)ln=pe===hl.part?[1.0,0.84,0.04]:[1.0,0.92,0.5]; }
      else if(hl&&me){var jid=tbGroupJoint(gid),k=jid&&jid===hl.sel?0.62:(jid&&jid===hl.hover?0.34:0); if(k){col=[c0[0]+(TB_HL[0]-c0[0])*k,c0[1]+(TB_HL[1]-c0[1])*k,c0[2]+(TB_HL[2]-c0[2])*k];ln=[1.0,0.45,0.0];metal=false;}}
      if(arm&&robot.ghost>0.5){var gf=robot.fade||0;gh=true;ln=[0.6+(wbg[0]-0.6)*gf,0.6+(wbg[1]-0.6)*gf,0.62+(wbg[2]-0.62)*gf];}
      if(me&&it.mo&&mf>0.01){ if(mf>0.97)return; gh=true; var b0=ln||wl; ln=[b0[0]+(wbg[0]-b0[0])*mf,b0[1]+(wbg[1]-b0[1])*mf,b0[2]+(wbg[2]-b0[2])*mf]; }
    }
    gl.uniform1f(U.uGhost,gh?1:0);
    draw(R.meshes[it.m],m4from34(R.tmp2),col,pm,1,ln,metal);
  }
  for(var ri=0;ri<robots.length;ri++){var robot=robots[ri],me=ri===0,v=robot.vals,key;
    // the right arm is drawn as a true mirror of the left: pose the left chain with the right arm's joint values, mirrored
    var vm={lift:v.lift,clav:-(v.clav||0),L1:-(v.R1||0),L2:v.R2,L3:v.R3,L4:-(v.R4||0),L5:v.R5,L6:v.R6,L7:-(v.R7||0)}; tbUpdate(bot,vm); for(key in R.mr)R.mr[key].set(gs[idx[key]].m);
    tbUpdate(bot,v);
    var ch=Math.cos(robot.heading),sh=Math.sin(robot.heading); root=[ch,0,sh,robot.px,0,1,0,-bot.ymin,-sh,0,ch,robot.pz]; var rootM=[-ch,0,sh,robot.px,0,1,0,-bot.ymin,sh,0,ch,robot.pz];
    for(i=0;i<R.inst.length;i++){var it=R.inst[i],sd=it.e.charAt(it.e.length-1);
      if(sd==='R'||(robot.armsOnly&&sd!=='L')||(tg&&tg.only&&tg.only.indexOf(it.e)<0))continue;
      inst(it,gs[idx[it.g]].m,root,it.g,it.e,robot,me);
      if(sd==='L'&&!(tg&&tg.only))inst(it,R.mr[it.g],rootM,'R'+it.g.slice(1),it.e.slice(0,-1)+'R',robot,me);
    }
  }
  gl.uniform1f(U.uGhost,0); tbUpdate(bot,robots[0].vals);
  if(tg){var out=new Uint8Array(bw*bh*4); gl.readPixels(0,0,bw,bh,gl.RGBA,gl.UNSIGNED_BYTE,out); gl.bindFramebuffer(gl.FRAMEBUFFER,null); return out;}
  if(pick&&pick[2]){ // fingers: pick[2] is how far off they may be, and the joint pick[3] wins over a closer one
    var sc=bw/cam.W,rr=Math.ceil(pick[2]*sc),n=2*rr+1,near=new Uint8Array(n*n*4),best=null,bd=1e9,nx,ny,o,d2,nj;
    gl.readPixels(Math.round(pick[0]*sc)-rr,Math.round((1-pick[1]/cam.H)*bh)-rr,n,n,gl.RGBA,gl.UNSIGNED_BYTE,near); gl.bindFramebuffer(gl.FRAMEBUFFER,null);
    for(ny=0;ny<n;ny+=2)for(nx=0;nx<n;nx+=2){ o=(ny*n+nx)*4; if(!near[o]||near[o]>gs.length)continue; d2=(nx-rr)*(nx-rr)+(ny-rr)*(ny-rr); if(d2>rr*rr)continue;
      nj=tbGroupJoint(gs[near[o]-1].id); if(!nj)continue; if(nj===pick[3])d2-=rr*rr; if(d2<bd){bd=d2;best=nj;} }
    return best?{joint:best}:null; }
  if(pick){var px=new Uint8Array(4); gl.readPixels(Math.round(pick[0]/cam.W*bw),Math.round((1-pick[1]/cam.H)*bh),1,1,gl.RGBA,gl.UNSIGNED_BYTE,px); gl.bindFramebuffer(gl.FRAMEBUFFER,null); return px[0]>0&&px[0]<=gs.length?{joint:tbGroupJoint(gs[px[0]-1].id),part:px[1]>0&&px[1]<=TB_E.length?tbPartOf(TB_E[px[1]-1]):null}:null;}
  return root;
}
// A canvas standing in the 3D scene, so whatever is in front of it covers it. P: its corners, bottom left, bottom right, top left, top right.
function tbGLText(R,cam,cv,P,alpha,fresh){
  var gl=R.gl,T=R.txt;
  if(!T){ var sh=function(t,src){var s=gl.createShader(t);gl.shaderSource(s,src);gl.compileShader(s);return s;},pr=gl.createProgram();
    gl.attachShader(pr,sh(gl.VERTEX_SHADER,'attribute vec3 aP;attribute vec2 aT;uniform mat4 uVP;varying vec2 vT;void main(){vT=aT;gl_Position=uVP*vec4(aP,1.0);}'));
    gl.attachShader(pr,sh(gl.FRAGMENT_SHADER,'precision mediump float;varying vec2 vT;uniform sampler2D uS;uniform float uA;void main(){gl_FragColor=texture2D(uS,vT)*uA;}'));
    gl.bindAttribLocation(pr,0,'aP');gl.bindAttribLocation(pr,1,'aT');gl.linkProgram(pr); if(!gl.getProgramParameter(pr,gl.LINK_STATUS))console.error(gl.getProgramInfoLog(pr));
    T=R.txt={pr:pr,b:gl.createBuffer(),t:gl.createTexture(),uVP:gl.getUniformLocation(pr,'uVP'),uA:gl.getUniformLocation(pr,'uA')}; fresh=true; }
  gl.bindTexture(gl.TEXTURE_2D,T.t);
  if(fresh){ gl.pixelStorei(gl.UNPACK_PREMULTIPLY_ALPHA_WEBGL,true); gl.texImage2D(gl.TEXTURE_2D,0,gl.RGBA,gl.RGBA,gl.UNSIGNED_BYTE,cv); gl.pixelStorei(gl.UNPACK_PREMULTIPLY_ALPHA_WEBGL,false);
    [[gl.TEXTURE_MIN_FILTER,gl.LINEAR],[gl.TEXTURE_MAG_FILTER,gl.LINEAR],[gl.TEXTURE_WRAP_S,gl.CLAMP_TO_EDGE],[gl.TEXTURE_WRAP_T,gl.CLAMP_TO_EDGE]].forEach(function(q){gl.texParameteri(gl.TEXTURE_2D,q[0],q[1]);}); }
  var uv=[[0,1],[1,1],[0,0],[1,0]],d=[],i; for(i=0;i<4;i++)d.push(P[i][0],P[i][1],P[i][2],uv[i][0],uv[i][1]);
  gl.useProgram(T.pr);gl.uniformMatrix4fv(T.uVP,false,cam.vp);gl.uniform1f(T.uA,alpha);gl.bindBuffer(gl.ARRAY_BUFFER,T.b);gl.bufferData(gl.ARRAY_BUFFER,new Float32Array(d),gl.DYNAMIC_DRAW);
  gl.enableVertexAttribArray(0);gl.vertexAttribPointer(0,3,gl.FLOAT,false,20,0);gl.enableVertexAttribArray(1);gl.vertexAttribPointer(1,2,gl.FLOAT,false,20,12);gl.disableVertexAttribArray(2);
  gl.enable(gl.BLEND);gl.blendFunc(gl.ONE,gl.ONE_MINUS_SRC_ALPHA);gl.depthMask(false);gl.drawArrays(gl.TRIANGLE_STRIP,0,4);gl.depthMask(true);gl.disable(gl.BLEND);
}
