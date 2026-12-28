// Solids a ray is inside, innermost last, as PtMediumStack in mat_ext.h. A
// scene with dielectric_priority runs on the CPU, so the order here is only
// the order of entry.
struct Media { id:array<u32,8>, n:u32, }
fn topmost(m:ptr<function,Media>)->u32 {
    if((*m).n==0u) {return none;}
    return (*m).id[(*m).n-1u];
}
fn holds(m:ptr<function,Media>,id:u32)->bool {
    for(var i=0u;i<(*m).n;i++) {
        if((*m).id[i]==id) {return true;}
    }
    return false;
}
fn enter(m:ptr<function,Media>,id:u32) {
    if(holds(m,id)) {return;}
    if((*m).n<8u) {(*m).n++;}
    (*m).id[(*m).n-1u]=id;
}
fn leave(m:ptr<function,Media>,id:u32) {
    var kept=0u;
    for(var i=0u;i<(*m).n;i++) {
        let k=(*m).id[i];
        if(k!=id) {(*m).id[kept]=k;kept++;}
    }
    (*m).n=kept;
}
// Leaving a solid while a later one still surrounds the ray changes nothing.
fn hidden(m:ptr<function,Media>,id:u32,front:bool)->bool {
    return !front && (*m).n>0u && topmost(m)!=id;
}
fn indexAtWave(id:u32,lambda:f32)->f32 {
    let m=objects[id];
    if(m.optic.z>0. && lambda>0.) {return m.medium.w+m.optic.z*(1./sq(lambda)-1./sq(.5876));}
    return m.medium.w;
}
// Relative index of a boundary that is not hidden, exactly 1 if both sides match.
fn relative(m:ptr<function,Media>,id:u32,ior:f32,front:bool,lambda:f32)->f32 {
    if(front) {
        let from_=topmost(m);
        if(from_==none) {return 1./ior;}
        let a=indexAtWave(from_,lambda);
        return select(a/ior,1.,a==ior);
    }
    var past=topmost(m);
    if(past==id) {
        past=none;
        if((*m).n>1u) {past=(*m).id[(*m).n-2u];}
    }
    if(past==none) {return ior;}
    let b=indexAtWave(past,lambda);
    return select(ior/b,1.,b==ior);
}
// One GGX microfacet of a frosted boundary, as pt_rough_dielectric in bsdf.c.
const Lost=0u;const Mirrored=1u;const Bent=2u;const Trapped=3u;
struct Facet { d:vec3f, way:u32, gain:vec3f, }
fn frosted(id:u32,s:Surface,d:vec3f,eta:f32,rough:f32,depth:u32,u:vec3f)->Facet {
    var f=Facet(d,Lost,vec3f(0));
    let a=vec2f(max(1.e-4,rough*rough));
    let view=-d*s.axes;
    if(view.z<=1.e-6) {return f;}
    let h=unit(s.axes*normalSample(view,a,disk(u.x,saturate(u.y))));
    let vh=min(-dot(d,h),1.);
    if(vh<=1.e-6) {return f;}
    let ct=sqrt(saturate(1.-eta*eta*(1.-vh*vh)));
    var rho=vec3f(1);
    if(ct>0.) {
        rho=vec3f(dielectric(vh,eta,ct));
        if(objects[id].film.x>0.) {rho=reflectance(id,select(ct,vh,s.front));}
    }
    let share=saturate((rho.x+rho.y+rho.z)/3.);
    var p=select(share,max(share,.15),depth<4u);
    if(share<=1.e-6) {p=0.;}
    else if(share>=1.-1.e-6 || ct<=0.) {p=1.;}
    if(p>=1. || (p>0. && u.z<p)) {
        f.d=unit(reflect(d,h));
        let l=f.d*s.axes;
        if(l.z<=0. || dot(f.d,s.geometric)<=0.) {return f;}
        f.gain=rho/p*smith(l,a);
        f.way=select(Mirrored,Trapped,ct<=0.);
    } else {
        f.d=unit(eta*d+(eta*vh-ct)*h);
        let l=f.d*s.axes;
        if(l.z>=0. || dot(f.d,s.geometric)>=0. || dot(f.d,h)>=0.) {return f;}
        f.gain=(1.-rho)/max(1.-p,1.e-6)*smith(vec3f(l.xy,-l.z),a);
        f.way=Bent;
    }
    if(!(peak(f.gain)>0.)) {f.way=Lost;}
    return f;
}
