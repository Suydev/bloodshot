// No adapter or shader entry depends on film identity. The packet selects
// work; explicit requests always return failures rather than CPU stand-ins.
#include "packet.h"
#include "../../rows.h"
#ifdef _WIN32
#include "../../../win/compat.h"
#else
#include <pthread.h>
#endif
#include <stdatomic.h>
#include <stdio.h>

static const char tables[]={
#embed "tables.wgsl.inc"
,0};
static const char pages[]={
#embed "pages.wgsl.inc"
,0};
static const char hearth[]={
#embed "plume.wgsl.inc"
,0};
static const char query[]={
#embed "query.wgsl.inc"
,0};
static const char kernels[]={
#embed "film.wgsl.inc"
,
#embed "hit.wgsl.inc"
,
#embed "detail.wgsl.inc"
,
#embed "texture.wgsl.inc"
,
#embed "air.wgsl.inc"
,
#embed "coat.wgsl.inc"
,
#embed "fiber.wgsl.inc"
,
#embed "fuzz.wgsl.inc"
,
#embed "closure.wgsl.inc"
,
#embed "corona.wgsl.inc"
,
#embed "stellar.wgsl.inc"
,
#embed "aperture.wgsl.inc"
,
#embed "light.wgsl.inc"
,
#embed "thermal.wgsl.inc"
,
#embed "pane.wgsl.inc"
,
#embed "reuse.wgsl.inc"
,
#embed "probes.wgsl.inc"
,
#embed "path.wgsl.inc"
,0};

enum { MapsOn=1, GlossOn=2, GlassOn=4, DetailOn=8, CoatOn=16, AirOn=32, DiOn=64, GridOn=128,
       PaneOn=256, StarOn=512, PaintOn=1024, LocalOn=2048, SkinOn=4096, FiberOn=8192, FuzzOn=16384, PomOn=32768, Paged=65536,
           FireOn=131072, MediaOn=262144, QueryOn=524288, Cache=12 };
typedef struct {
  uint64_t used;
  unsigned key;
  WGPUComputePipeline path,seed,bake;
} Kernels;
typedef struct {
  WGPUDevice device;
  uint64_t stamp;
  Kernels cache[Cache];
  Storage tables;
} SharedCache;
static pthread_once_t cache_once=PTHREAD_ONCE_INIT;
static pthread_key_t cache_key;
static bool cache_key_ok;
static void cache_clear(SharedCache *sc) {
  for (unsigned i=0;i<Cache;i++) {
    if (sc->cache[i].path) wgpuComputePipelineRelease(sc->cache[i].path);
    if (sc->cache[i].seed) wgpuComputePipelineRelease(sc->cache[i].seed);
    if (sc->cache[i].bake) wgpuComputePipelineRelease(sc->cache[i].bake);
    sc->cache[i]=(Kernels){0};
  }
  bs_release(&sc->tables);
  sc->device=NULL;
  sc->stamp=0;
}
static void cache_drop(void *ptr) {
  SharedCache *sc=ptr;
  if (!sc) return;
  cache_clear(sc);
  free(sc);
}
static void cache_init_key(void) { cache_key_ok=pthread_key_create(&cache_key,cache_drop)==0; }
// Mirrors bs_compute()'s per-thread device lifetime while releasing cached
// pipelines and LUT storage on thread exit or when the device handle changes.
static SharedCache *cache_get(WGPUDevice device) {
  pthread_once(&cache_once,cache_init_key);
  if (!cache_key_ok) return NULL;
  SharedCache *sc=pthread_getspecific(cache_key);
  if (!sc) {
    sc=calloc(1,sizeof *sc);
    if (!sc) return NULL;
    if (pthread_setspecific(cache_key,sc)!=0) { free(sc); return NULL; }
  }
  if (sc->device!=device) { cache_clear(sc); sc->device=device; }
  return sc;
}

static unsigned capability(const Exposure *e) {
  const World *w=e->world;
  const float *c=w->c;
  unsigned key=0;
  if (c[BS_CAM_DI_CANDIDATES]) key|=DiOn;
  if (c[BS_CAM_PROBE_ITERS]) key|=GridOn;
  if (w->mists || w->contact_range || w->fog0.x>0.f) key|=LocalOn;
  if (c[BS_CAM_AIR_SIGMA_S] || c[BS_CAM_AIR_SIGMA_A]) key|=AirOn;
  for (unsigned j=0;j<w->count;j++) {
    const Material *m=&w->objects[j].m;
    if (w->bank->meshes[w->objects[j].mesh].span.count&PaintBit) key|=PaintOn;
    if (m->finish.w==BS_DRAW_FOG) continue;
    if (m->finish.w==BS_DRAW_PLUME) { key|=FireOn; continue; }
    if (m->finish.w==BS_DRAW_STAR) key|=StarOn;
    if (m->finish.w==BS_DRAW_OPTICAL_SHELL) key|=PaneOn;
    if (m->finish.w==BS_DRAW_INSTANCE && ((uint32_t)m->origin.w&BS_DRAW_TRANSPARENT_SHADOWS_BIT)) key|=PaneOn;
    if (m->finish.w==BS_DRAW_PANE) {
      key|=PaneOn;
      if (m->maps.z) key|=MapsOn;
      continue;
    }
    if ((m->finish.w==BS_DRAW_SPOT || m->finish.w==BS_DRAW_POINT_LIGHT) && m->lamp.y) key|=MapsOn;
    if (m->finish.w>0) continue;
    if (m->finish.y || m->detail.w || m->x.w || m->z.w || (!m->finish.w && m->lamp.x)) key|=DetailOn;
    if (!m->finish.w && m->finish.x) key|=GlossOn|CoatOn;
    if (m->close_z.w>0 || peak(m->media.xyz)>0) key|=SkinOn;
    if (!m->finish.w && m->cone.w==6) key|=FiberOn;
    if (!m->finish.w && m->fuzz.w>0) key|=FuzzOn;
    if (!m->finish.w && m->aux_maps.z>0 && m->aux_maps.w>0) key|=PomOn;
    if (!m->finish.w && (m->film.w!=1 || m->emit.w || m->base.w>0 || m->pbr.z!=0)) key|=GlossOn;
    if (m->medium.w>1) key|=GlassOn;
    if (m->maps.x || m->maps.y || m->maps.z || m->pbr.x || m->pbr.y || m->pbr.z ||
        m->y.w || m->scatter.w ||
        (m->finish.w==BS_DRAW_INSTANCE && (m->aux_maps.x || m->aux_maps.y || m->aux_maps.z)) ||
        (m->finish.w==BS_DRAW_REGOLITH && m->lamp.y)) key|=MapsOn;
  }
  if (e->control&Generic) key|=Paged-1;
  if (e->media) key|=MediaOn;
  return key;
}
// A bounded LRU of entry points. A generic spatial PSO may include grid
// and DI code but must never issue or compile these passes on an empty grid.
static Kernels *compile(Compute *g,SharedCache *sc,unsigned key,bool seed,bool bake) {
  Kernels *p=sc->cache;
  for (unsigned i=0;i<Cache;i++) {
    Kernels *k=sc->cache+i;
    if (k->key==key && k->used) { p=k; break; }
    if (k->used<p->used) p=k;
  }
  if (p->key!=key) {
    if (p->path) wgpuComputePipelineRelease(p->path);
    if (p->seed) wgpuComputePipelineRelease(p->seed);
    if (p->bake) wgpuComputePipelineRelease(p->bake);
    *p=(Kernels){.key=key};
  }
  p->used=++sc->stamp;
  if (!p->path || (seed && !p->seed) || (bake && !p->bake)) {
    static const char *const flags[]={"Maps","Gloss","Glass","Detail","Coat","Air","DI","Grid","Pane","Star","Paint","Local",
        "Skin","Fiber","Fuzz","Pom"};
    const char *thermal=key&FireOn ? hearth : "const hasFire=false;fn sampleVolume(p:vec3f)->vec4f {return vec4f(0); }\n";
    const char *media_hdr=key&MediaOn ? "const hasMedia=true;\n" : "const hasMedia=false;\n";
    const char *header=key&Paged ? pages : tables;
    // WGSL wants its enable directives before any declaration.
    const char *walk=key&QueryOn ? query :
      "fn hardware(r:Ray,mask:u32,start:f32,end:f32)->Hit {return Hit(end,vec2f(0),none,none);}\n";
    size_t tlen=strlen(thermal),mlen=strlen(media_hdr),hlen=strlen(header),wlen=strlen(walk);
    char *source=malloc(640+tlen+mlen+hlen+wlen+sizeof kernels);
    if (!source) return NULL;
    int n=snprintf(source,640,"%sconst hasQuery=%s;\n",key&QueryOn ? "enable wgpu_ray_query;\n" : "",
                   key&QueryOn ? "true" : "false");
    for (unsigned i=0;i<sizeof flags/sizeof flags[0];i++) {
      int written=snprintf(source+n,640-n,"const has%s=%s;\n",flags[i],key&(1u<<i) ? "true" : "false");
      if (written<0 || n+written>=640) { free(source); return NULL; }
      n+=written;
    }
    size_t pos=(size_t)n;
    memcpy(source+pos,thermal,tlen);
    pos+=tlen;
    memcpy(source+pos,media_hdr,mlen);
    pos+=mlen;
    memcpy(source+pos,header,hlen);
    pos+=hlen;
    memcpy(source+pos,walk,wlen);
    pos+=wlen;
    memcpy(source+pos,kernels,sizeof kernels);
    WGPUComputePipeline (*make)(Compute *,const char *,const char *)=key&QueryOn ? bs_wgsl_queries : bs_wgsl;
    bool ok=(p->path || (p->path=make(g,source,"trace"))!=NULL) &&
            (!seed || p->seed || (p->seed=make(g,source,"seed"))!=NULL) &&
            (!bake || p->bake || (p->bake=make(g,source,"bake"))!=NULL);
    free(source);
    if (!ok) return NULL;
  }
  if (!sc->tables.size) {
    size_t bytes;
    const void *lut=pt_energy(&bytes);
    unsigned char *tables=malloc(sizeof pt_sobol+bytes);
    if (!tables) return NULL;
    memcpy(tables,pt_sobol,sizeof pt_sobol);
    memcpy(tables+sizeof pt_sobol,lut,bytes);
    bool ok=bs_upload(g,&sc->tables,tables,sizeof pt_sobol+bytes);
    free(tables);
    if (!ok) return NULL;
  }
  return p;
}
// Submit and drain between sample batches so a high-spp tile never holds a
// single command buffer past the OS GPU watchdog (Windows TDR / Linux DRM).
static bool flush_batch(Compute *g,WGPUCommandEncoder *enc) {
  WGPUCommandBuffer cb=wgpuCommandEncoderFinish(*enc,NULL);
  wgpuCommandEncoderRelease(*enc);
  *enc=NULL;
  if (!cb) return false;
  wgpuQueueSubmit(g->queue,1,&cb);
  wgpuCommandBufferRelease(cb);
  wgpuDevicePoll(g->device,true,NULL);
  if (g->instance) wgpuInstanceProcessEvents(g->instance);
  *enc=wgpuDeviceCreateCommandEncoder(g->device,NULL);
  return *enc!=NULL;
}
typedef struct {
  const Exposure *e;
  const Pixel *in;
  // Pixels in the strip, its first pixel in the image, then the eye media plane.
  size_t size,offset,media;
  unsigned count;
  bool split;
  atomic_bool incomplete;
} Strip;
static void unpack(void *ptr,unsigned y) {
  Strip *s=ptr;
  const Exposure *e=s->e;
  for (size_t j=(size_t)y*e->width,end=j+e->width;j<end;j++) {
    const Pixel *p=s->in+j;
    size_t at=s->offset+j;
    if (!p->samples || p->samples>s->count) { atomic_store_explicit(&s->incomplete,true,memory_order_relaxed); return; }
    V4 glossy=s->split ? s->in[s->size+j].total : (V4){0};
    if (s->split && e->glossy) { e->output[at]=p->total; e->glossy[at]=glossy; }
    else e->output[at]=s->split ? p->total+glossy : p->total;
    if (e->media) {
      const Pixel *mp=s->in+s->media+j;
      e->media[at]=(PtMedia){mp->total.xyz,mp->normal_z.xyz,mp->tint_rough.xyz};
    }
    if (e->budget) {
      Guide *guide=e->guide+at;
      if (guide->id!=p->id) { guide->id=UINT32_MAX-1; guide->tint=rgb(1); }
    } else if (e->guide) e->guide[at]=(Guide){.normal=p->normal_z.xyz,.tint=p->tint_rough.xyz,
                 .local=rgb(0),.z=p->normal_z.w,.rough=p->tint_rough.w,.id=p->id,.second=p->second};
  }
}
static const char *trace(Compute *g,TraceBuffers *b,unsigned key,Exposure *e,const Layout *layout) {
  const float *c=e->world->c;
  unsigned passes=(unsigned)c[BS_CAM_PROBE_ITERS];
  SharedCache *sc=cache_get(g->device);
  Kernels *psos=sc ? compile(g,sc,key,c[BS_CAM_DI_CANDIDATES] && (e->world->light_count || e->world->dome),passes>0) : NULL;
  if (!psos) return "cannot initialize wgpu tracer";
  Batch packet={.width=e->width,.height=e->height,.mode=e->control,.panes=e->world->panes};
  bs_push(g);
  const char *err=pt_pack(g,b,e->world,layout,&packet);
  if (!bs_pop(g)) {
    b->bank_version=b->maps_version=0;
    return "cannot upload wgpu trace tables";
  }
  if (err) return err;
  unsigned count=(unsigned)e->world->c[BS_CAM_SPP];
  const World *w=e->world;
  if (c[BS_CAM_HISTORY_COUNT] || w->stellar) count=hi(count,c[BS_CAM_EDGE_BUDGET]);
  if (w->orbit) count=hi(count,64);
  packet.orbit=w->orbit ? (uint32_t)(w->orbit-w->objects) : UINT32_MAX;
  packet.draws=w->count;
  packet.stellar=w->stellar;
  packet.count=count;
  // Bound the command workload as well as storage. A chunk resumes the
  // exact previous sums in increasing Sobol order, independent of tiling.
  unsigned group=16,steps=(count+group-1)/group;
  unsigned rows=layout->rows;
  // Reserve a full interior tile including both halos before writing the
  // probe lattice: a later reallocation would discard the first tile's bake.
  packet.rows=rows;
  packet.origin=lo(6,e->height-rows);
  size_t full=pt_tile(e,&packet);
  if (!bs_reserve(g,&b->aux,full,WGPUBufferUsage_Storage|WGPUBufferUsage_CopyDst))
    return "cannot allocate wgpu path fields";
  Extras extra={0};
  err=pt_volume(g,b,w,&packet,&extra);
  if (!err && key&QueryOn) err=pt_query(g,b,w,&extra);
  if (err) return err;
  // Keep Pixel at 96 bytes: store the optional glossy lobe plane right after
  // the diffuse strip, and the optional eye-media AOV plane right after that.
  bool split=c[BS_CAM_DENOISE_PASSES]!=0;
  bool media=e->media!=NULL;
  size_t media_plane=split ? 2 : 1;
  size_t planes=media_plane+(media ? 1 : 0);
  size_t n=(size_t)rows*e->width*planes*sizeof(Pixel);
  if (!bs_reserve(g,&b->result,n,WGPUBufferUsage_Storage|WGPUBufferUsage_CopySrc|WGPUBufferUsage_CopyDst) ||
      !bs_reserve(g,&b->read,n,WGPUBufferUsage_MapRead|WGPUBufferUsage_CopyDst))
    return "cannot allocate wgpu path pixels";
  // Only an uneven sample budget is uploaded; results are read in place.
  Pixel *budget=e->budget ? malloc((size_t)rows*e->width*sizeof(Pixel)) : NULL;
  size_t batch_bytes=(steps+passes)*sizeof(Batch);
  if (!bs_reserve(g,&b->batch,batch_bytes,WGPUBufferUsage_Uniform|WGPUBufferUsage_CopyDst)) {
    free(budget); return "cannot allocate wgpu batch uniforms";
  }
  Batch *batch=malloc(batch_bytes);
  if ((e->budget && !budget) || !batch) {
    free(budget);
    free(batch);
    return "cannot allocate wgpu readback";
  }
  unsigned mask=0x1ff;
  if (layout->paged) {
    WGPUTextureView views[]={b->nodes.view,b->indices.view,b->vertices.view,b->atlas.view};
    for (unsigned j=0;j<4;j++) {
      WGPUBindGroupEntry entry=WGPU_BIND_GROUP_ENTRY_INIT;
      entry.binding=2+j;
      entry.textureView=views[j];
      mask&=~(1u<<entry.binding);
      extra.entries[extra.count++]=entry;
    }
  }
  for (unsigned y=0;y<e->height;y+=rows) {
    packet.rows=rows<e->height-y ? rows : e->height-y;
    packet.origin=y;
    if (pt_tile(e,&packet)>full) { err="invalid wgpu reservoir halo"; break; }
    if (e->backdrop) {
      wgpuQueueWriteBuffer(g->queue,b->aux.handle,packet.backdrop*sizeof(V4),e->backdrop+4ull*y*e->width,
                           packet.rows*e->width*sizeof(V4));
    }
    for (unsigned j=0;j<passes;j++) {
      packet.iteration=j;
      batch[steps+j]=packet;
    }
    for (unsigned j=0;j<steps;j++) {
      packet.first=j*group;
      packet.end=count<(j+1)*group ? count : (j+1)*group;
      batch[j]=packet;
    }
    wgpuQueueWriteBuffer(g->queue,b->batch.handle,0,batch,batch_bytes);
    if (e->budget) {
      size_t strip=packet.rows*e->width;
      memset(budget,0,strip*sizeof(Pixel));
      for (size_t i=0;i<strip;i++)
        budget[i].samples=e->budget[e->width*y+i];
      wgpuQueueWriteBuffer(g->queue,b->result.handle,0,budget,strip*sizeof(Pixel));
    }
    bs_push(g);
    WGPUCommandEncoder enc=wgpuDeviceCreateCommandEncoder(g->device,NULL);
    Binding args[]={{b->batch,0},{b->objects,0},{b->nodes.buffer,0},{b->indices.buffer,0},
                    {b->vertices.buffer,0},{b->atlas.buffer,0},{sc->tables,0},{b->result,0},{b->aux,0}};
    bool ok=enc!=NULL;
    // Each compute pass ends before the next reads its immutable result.
    // Prepasses don't bind the path output (binding 7).
    unsigned input_mask=mask&~(1u<<7);
    if (!y) for (unsigned j=0;ok && j<passes;j++) {
      args[0].offset=(steps+j)*sizeof(Batch);
      args[0].storage.size=args[0].offset+sizeof(Batch);
      ok=bs_dispatch_inputs(g,enc,psos->bake,args,input_mask,&extra,((unsigned)c[BS_CAM_PROBE_W]+3)/4,
                          ((unsigned)c[BS_CAM_PROBE_H]+3)/4,((unsigned)c[BS_CAM_PROBE_D]+3)/4);
    }
    if (ok && packet.di_fields) {
      args[0].offset=0;
      args[0].storage.size=sizeof(Batch);
      ok=bs_dispatch_inputs(g,enc,psos->seed,args,input_mask,&extra,(e->width+7)/8,(packet.di_rows+7)/8,1);
    }
    if (ok && steps && ((!y && passes) || packet.di_fields)) ok=flush_batch(g,&enc);
    for (unsigned j=0;ok && j<steps;j++) {
      args[0].offset=j*sizeof(Batch);
      args[0].storage.size=args[0].offset+sizeof(Batch);
      ok=bs_dispatch_inputs(g,enc,psos->path,args,mask,&extra,(e->width+7)/8,(packet.rows+7)/8,1);
      if (ok && j+1<steps) ok=flush_batch(g,&enc);
    }
    size_t size=(size_t)e->width*packet.rows;
    Strip strip={.e=e,.size=size,.offset=(size_t)y*e->width,.media=media_plane*size,.count=count,.split=split};
    strip.in=ok ? bs_map(g,enc,b->result,b->read,size*planes*sizeof(Pixel)) : NULL;
    if (enc) wgpuCommandEncoderRelease(enc);
    if (!bs_pop(g) || !strip.in) {
      if (strip.in) bs_unmap(b->read);
      err="wgpu path dispatch or readback failed";
      break;
    }
    bs_rows(packet.rows,unpack,&strip);
    bs_unmap(b->read);
    if (atomic_load_explicit(&strip.incomplete,memory_order_relaxed)) { err="incomplete wgpu path tile"; break; }
  }
  if (!err && split && e->glossy) e->has_glossy=true;
  if (!err && getenv("BLOODSHOT_GPU_INFO")) {
    size_t table=b->nodes.capacity+b->indices.capacity+b->vertices.capacity+b->atlas.capacity;
    size_t allocated=sc->tables.size+b->batch.size+b->objects.size+b->result.size+b->read.size+b->aux.size;
    const Volume *v=&b->volume;
    size_t volume=8ull*v->width*v->height*v->depth;
    fprintf(stderr,"trace: wgpu %ux%u, %u spp, %u strips x %u batches, variant=%u, DI=%u grids=%u, "
            "buffers=%zu B, pages=%zu B, volume=%zu B, geometry write=%zu B, atlas write=%zu B, rays=%s\n",e->width,e->height,count,
                (e->height+rows-1)/rows,
            steps,key,packet.di_fields,passes,allocated+(layout->paged ? 0 : table),layout->paged ? table : 0,volume,
            b->vertices.written+b->nodes.written+b->indices.written,b->atlas.written,key&QueryOn ? "hardware" : "shader");
  }
  free(budget); free(batch);
  return err;
}
static atomic_flag fallback_noted=ATOMIC_FLAG_INIT;
static void note_cpu_fallback(const char *reason,const char *detail) {
  if (getenv("BLOODSHOT_GPU_INFO")) {
    if (detail && detail[0]) fprintf(stderr,"trace: CPU (%s: %s)\n",reason,detail);
    else fprintf(stderr,"trace: CPU (%s)\n",reason);
    return;
  }
  if (atomic_flag_test_and_set_explicit(&fallback_noted,memory_order_relaxed)) return;
  if (detail && detail[0])
    fprintf(stderr,"trace: falling back to CPU (%s: %s); set BLOODSHOT_TRACE=cpu to silence or BLOODSHOT_GPU_INFO=1 for details\n",
            reason,detail);
  else
    fprintf(stderr,"trace: falling back to CPU (%s); set BLOODSHOT_TRACE=cpu to silence or BLOODSHOT_GPU_INFO=1 for details\n",
            reason);
}
const char *pt_gpu(Scene *s,Exposure *e,bool *active) {
  const char *mode=getenv("BLOODSHOT_TRACE");
  *active=false;
  if (mode && !strcmp(mode,"cpu")) return NULL;
  bool force=mode && !strcmp(mode,"wgpu");
  if (mode && !force && strcmp(mode,"auto")) return "BLOODSHOT_TRACE must be auto, cpu or wgpu";
  Layout layout;
  const char *err=pt_layout(e,false,&layout);
  if (err) {
    if (force) {
      if (getenv("BLOODSHOT_GPU_INFO")) fprintf(stderr,"trace: failed (%s)\n",err);
      return err;
    }
    note_cpu_fallback(err,NULL);
    return NULL;
  }
  Compute *g=bs_compute();
  if (!g->device || g->software) {
    if (!force) {
      if (!g->device) note_cpu_fallback("no hardware GPU adapter",g->error);
      else note_cpu_fallback("software adapter",g->adapter);
      return NULL;
    }
    if (!g->device) return g->error;
  }
  unsigned key=capability(e);
  if (!s->device) s->device=calloc(1,sizeof(TraceBuffers));
  if (!s->device) return "cannot allocate wgpu path state";
  Layout wide;
  if (g->queries && !pt_layout(e,true,&wide)) {
    unsigned hard=key|(wide.paged ? Paged : 0)|(pt_queryable(e->world) ? QueryOn : 0);
    err=trace(g,s->device,hard,e,&wide);
    if (!err) { *active=true; return NULL; }
    // Lost devices and full memory also fail below, with their own message.
    fprintf(stderr,"trace: hardware ray queries off (%s%s%s)\n",err,g->error[0] ? ": " : "",g->error);
    pt_query_clear(s->device);
    g->queries=false;
    g->error[0]=0;
  }
  if (layout.paged) key|=Paged;
  err=trace(g,s->device,key,e,&layout);
  *active=!err;
  if (err && g->error[0]) {
    fprintf(stderr,"%s: %s\n",err,g->error);
    return g->error;
  }
  return err;
}
