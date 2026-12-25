// Author-time geometry only. No host objects or callbacks in this context.
// Return indexed triangles. The host validates every number before saving OBJ.
(() => {
"use strict";
const tau = Math.PI*2;
const sub = (a,b) => a.map((v,i)=>v-b[i]);
const add = (a,b) => a.map((v,i)=>v+b[i]);
const mul = (a,s) => a.map(v=>v*s);
const dot = (a,b) => a[0]*b[0]+a[1]*b[1]+a[2]*b[2];
const cross = ([x,y,z],[a,b,c]) => [y*c-z*b,z*a-x*c,x*b-y*a];
const unit = a => mul(a,1/Math.max(1e-12,Math.hypot(...a)));
const mix = (a,b,t) => a.map((v,i)=>v+(b[i]-v)*t);
let seed = 17;
const rand = () => (seed = Math.imul(seed,1664525)+1013904223>>>0)/4294967296;
Math.random = rand;
function noise(x,y=0,z=0) {
    const f = [x,y,z].map(Math.floor);
    const u = sub([x,y,z],f).map(t=>t*t*(3-2*t));
    let sum=0;
    for(let i=0;i<8;i++){
        let h=17,w=1;
        for(let j=0;j<3;j++){
            const b=i>>j&1;
            h=Math.imul(h^(f[j]+b),0x45d9f3b);
            w*=b?u[j]:1-u[j];
        }
        h=Math.imul(h^(h>>>16),0x45d9f3b);
        sum+=w*h/2147483648;
    }
    return sum;
}
const parts=new Map(), library=new Map();
let current, points=0, triangles=0;
function part(name,fields={}) {
    if(typeof name!=="string" || !name.trim() || name.length>96) throw Error("Supply a short part name");
    if(!parts.has(name)) {
        if(parts.size>=32) throw Error("Use at most 32 mesh parts");
        parts.set(name,{name,fields:{},v:[],f:[]});
    }
    current=parts.get(name);
    Object.assign(current.fields,typeof fields==="string"?{color:fields}:fields);
}
function vertex(p,u=0,v=0) {
    if(!current) throw Error("Call part(name, fields) first");
    if(++points>150000) throw Error("Over 150k vertices. Reduce subdivisions or copies");
    current.v.push(...p.slice(0,3),u,v);
    return current.v.length/5-1;
}
function tri(a,b,c) {
    if(++triangles>240000) throw Error("Over 240k triangles. Reduce subdivisions or copies");
    current.f.push(a,b,c);
}
function mesh(vertices, faces) {
    const base=current.v.length/5;
    for(const [x,y,z,u,v] of vertices) vertex([x,y,z],u,v);
    const count=current.v.length/5-base;
    for(const f of faces) {
        for(const index of f) {
            if(!Number.isInteger(index) || index<0 || index>=count) throw Error("Index outside this mesh");
        }
        for(let i=2;i<f.length;i++) tri(base+f[0],base+f[i-1],base+f[i]);
    }
}
// Shared vertices across periodic seams keep normals continuous.
function grid(n,m,fn,wrap=false) {
    n=Math.max(1,Math.round(n)); m=Math.max(1,Math.round(m));
    const base=current.v.length/5, stride=wrap?n:n+1;
    for(let j=0;j<=m;j++) for(let i=0;i<stride;i++) {
        const u=i/n,v=j/m;
        const a=vertex(fn(u,v),u,v);
        if(j && i<n){
            const b=base+j*stride+(i+1)%stride;
            tri(a-stride,b-stride,a); tri(a,b-stride,b);
        }
    }
}
function oval(center,radii,n=12,m=8) {
    if(typeof radii==="number") radii=[radii,radii,radii];
    grid(n,m,(u,v)=>{
        const a=tau*u,b=Math.PI*(v-.5),r=Math.cos(b);
        return add(center,[Math.cos(a)*r*radii[0],Math.sin(b)*radii[1],-Math.sin(a)*r*radii[2]]);
    },true);
}
function bezier(a,b,c,d,steps=12) {
    steps=Math.round(steps);
    if(!(steps>=1 && steps<=4096)) throw Error("Use 1–4096 Bézier steps");
    return Array.from({length:steps+1},(_,i)=>{
        const t=i/steps, mid=mix(b,c,t);
        return mix(mix(mix(a,b,t),mid,t),mix(mid,mix(c,d,t),t),t);
    });
}
// Interpolating cubic spline with a parallel-transport frame for each ring.
function sweep(path,sides=10,steps=3,relief=0) {
    if(path.length<2 || path.length>8192) throw Error("Sweep requires 2–8192 [x,y,z,radius] samples");
    steps=Math.max(1,Math.round(steps)); sides=Math.max(3,Math.round(sides));
    const count=(path.length-1)*steps;
    if(!(count*sides<=150000)) throw Error("Too many sweep subdivisions");
    const rings=[];
    for(let i=0;i<count;i++){
        const j=Math.floor(i/steps),t=i/steps-j;
        const a=path[Math.max(0,j-1)],b=path[j],c=path[j+1],d=path[Math.min(j+2,path.length-1)];
        rings.push(b.map((x,k)=>x+.5*t*(c[k]-a[k]+t*(2*a[k]-5*x+4*c[k]-d[k]+t*(3*(x-c[k])+d[k]-a[k])))));
    }
    rings.push(path.at(-1));
    let axis;
    const base=current.v.length/5;
    for(let i=0;i<=count;i++){
        const dir=unit(sub(rings[Math.min(i+1,count)],rings[Math.max(i-1,0)]).slice(0,3));
        if(!axis || Math.abs(dot(axis,dir))>.999) axis=Math.abs(dir[0])<.8?[1,0,0]:[0,1,0];
        const other=unit(cross(dir,axis));
        axis=cross(other,dir);
        const p=rings[i];
        for(let j=0;j<sides;j++){
            const a=tau*j/sides,x=Math.cos(a),y=Math.sin(a);
            const r=Math.max(1e-6,p[3])*(1+relief*(noise(4*x,4*y,i*.16)+.45*noise(10*x,10*y,i*.65)));
            const k=vertex(add(p.slice(0,3),mul(add(mul(axis,x),mul(other,y)),r)),j/sides,i/count);
            if(i){
                const b=j+1===sides?k-sides+1:k+1;
                tri(k-sides,b-sides,k); tri(k,b-sides,b);
            }
        }
    }
    for(let j=2;j<sides;j++){
        const top=base+count*sides;
        tri(base,base+j,base+j-1); tri(top,top+j-1,top+j);
    }
}
// Define once, then bake transformed copies into the active material batch.
function define(name,fn) {
    const saved=current;
    current={v:[],f:[]};
    fn();
    library.set(name,current);
    current=saved;
}
function instance(name,position,scale=1,rotation=[0,0,0]) {
    const source=library.get(name);
    if(!source) throw Error("Undefined geometry "+name);
    const base=current.v.length/5;
    const s=typeof scale==="number"?[scale,scale,scale]:scale;
    const [a,b,c]=rotation.map(t=>t*Math.PI/180);
    const turn=(x,y,t)=>[x*Math.cos(t)-y*Math.sin(t),x*Math.sin(t)+y*Math.cos(t)];
    for(let i=0;i<source.v.length;i+=5){
        let x=source.v[i]*s[0],y=source.v[i+1]*s[1],z=source.v[i+2]*s[2];
        [y,z]=turn(y,z,a); [z,x]=turn(z,x,b); [x,y]=turn(x,y,c);
        vertex(add(position,[x,y,z]),source.v[i+3],source.v[i+4]);
    }
    // A reflection reverses face orientation. Preserve the original outward normals.
    const mirror=s[0]*s[1]*s[2]<0;
    for(let i=0;i<source.f.length;i+=3){
        const b=base+source.f[i+1], c=base+source.f[i+2];
        tri(base+source.f[i],mirror?c:b,mirror?b:c);
    }
}
// Surface nets. Place one vertex at the mean zero crossing of each active
// cell and connect four neighbours around each sign-changing lattice edge.
function smoothMin(a,b,k) {
    if(!(k>0)) return Math.min(a,b);
    const h=Math.max(0,k-Math.abs(a-b));
    return Math.min(a,b)-h*h/(4*k);
}
function surface(lo,hi,n,field) {
    n=Math.round(n);
    if(!(n>=3 && n<=80)) throw Error("Use 3–80 surface cells per axis");
    const w=n+1, step=[1,w,w*w], size=w*w*w;
    const samples=new Float32Array(size), ids=new Int32Array(size).fill(-1);
    const stepSize=mul(sub(hi,lo),1/n);
    const pos=(x,y,z)=>[lo[0]+x*stepSize[0],lo[1]+y*stepSize[1],lo[2]+z*stepSize[2]];
    for(let z=0;z<w;z++) for(let y=0;y<w;y++) for(let x=0;x<w;x++)
        samples[x+y*w+z*w*w]=field(...pos(x,y,z));
    const offsets=Array.from({length:8},(_,i)=>(i&1)+(i>>1&1)*w+(i>>2)*w*w);
    for(let z=0;z<n;z++) for(let y=0;y<n;y++) for(let x=0;x<n;x++){
        const i=x+y*w+z*w*w;
        let mask=0;
        for(let j=0;j<8;j++) if(samples[i+offsets[j]]<0) mask|=1<<j;
        if(!mask || mask===255) continue;
        const p=[0,0,0];
        let hits=0;
        for(let j=0;j<8;j++) for(let d=0;d<3;d++){
            if(j&(1<<d)) continue;
            const a=samples[i+offsets[j]], b=samples[i+offsets[j]+step[d]];
            if((a<0)===(b<0)) continue;
            for(let k=0;k<3;k++) p[k]+=k===d?a/(a-b):(j>>k&1);
            hits++;
        }
        ids[i]=vertex(pos(x+p[0]/hits,y+p[1]/hits,z+p[2]/hits),x/n,y/n);
        for(let d=0;d<3;d++){
            if((samples[i]<0)===(samples[i+step[d]]<0)) continue;
            const a=step[(d+1)%3], b=step[(d+2)%3];
            if(![x,y,z][(d+1)%3] || ![x,y,z][(d+2)%3]) continue;
            const q=[ids[i],ids[i-a],ids[i-a-b],ids[i-b]];
            if(samples[i]>=0) q.reverse();
            tri(q[0],q[1],q[2]); tri(q[0],q[2],q[3]);
        }
    }
}
const api={part,mesh,grid,oval,bezier,sweep,define,instance,noise,rand,surface,smoothMin};
Function(...Object.keys(api),'"use strict";\n'+source)(...Object.values(api));
return JSON.stringify(Array.from(parts.values(), p=>({...p, fields:JSON.stringify(p.fields)})));
})()
