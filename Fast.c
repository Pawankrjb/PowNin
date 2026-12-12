#include "Fast.h"
#include <sys/attr.h>
#include <sys/vnode.h>
#include <sys/stat.h>
#include <fcntl.h>
#include <unistd.h>
#include <dirent.h>
#include <stdlib.h>
#include <string.h>
#include <errno.h>

// A returned record has 4-byte alignment. Only read allocation for regular files.
#pragma pack(push,4)
struct Record {
 uint32_t length;
 attribute_set_t returned;
 attrreference_t name;
 fsobj_type_t type;
 off_t allocation;
};
#pragma pack(pop)
static int single(int fd,const char *name,DiskVisitor visit) {
 struct stat s;
 if(fstatat(fd,name,&s,AT_SYMLINK_NOFOLLOW)) return 1;
 if(S_ISDIR(s.st_mode)) visit(name,0,1);
 else if(S_ISREG(s.st_mode)) visit(name,s.st_blocks*512,0);
 return 0;
}
int diskChildren(const char *path,DiskVisitor visit,int (^cancelled)(void)) {
 int fd=open(path,O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC|O_RDONLY);
 if(fd<0)return 1;
 struct attrlist req={.bitmapcount=ATTR_BIT_MAP_COUNT,.commonattr=ATTR_CMN_RETURNED_ATTRS|ATTR_CMN_NAME|ATTR_CMN_OBJTYPE,.fileattr=ATTR_FILE_ALLOCSIZE};
 char *buf=malloc(65536);
 int partial=0,started=0;
 while(!cancelled()){
 int n=buf?getattrlistbulk(fd,&req,buf,65536,0):-1;
 if(n<0 && !started){
 DIR *dir=fdopendir(fd);
 if(!dir){partial=1;break;}
 while(!cancelled()){
 errno=0;struct dirent *d=readdir(dir);
 if(!d){if(errno)partial=1;break;}
 if(strcmp(d->d_name,".") && strcmp(d->d_name,".."))partial|=single(fd,d->d_name,visit);
 }
 closedir(dir);free(buf);return partial;
 }
 if(n<=0){if(n<0)partial=1;break;}
 started=1;
 char *cursor=buf;
 for(int i=0;i<n;i++){
 struct Record *r=(struct Record*)cursor;
 if(cursor+sizeof(uint32_t)>buf+65536 || r->length<24 || r->length>buf+65536-cursor){partial=1;break;}
 cursor+=r->length;
 if(!(r->returned.commonattr&ATTR_CMN_NAME)||r->length<32){partial=1;continue;}
 char *name=(char*)&r->name+r->name.attr_dataoffset;
 if(name<(char*)r || name>=cursor || !memchr(name,0,cursor-name)){partial=1;continue;}
 if(!(r->returned.commonattr&ATTR_CMN_OBJTYPE)||r->length<36){partial|=single(fd,name,visit);continue;}
 if(r->type==VDIR)visit(name,0,1);
 else if(r->type==VREG){
 if((r->returned.fileattr&ATTR_FILE_ALLOCSIZE)&&r->length>=sizeof(*r))visit(name,r->allocation,0);
 else partial|=single(fd,name,visit);
 }
 }
 }
 free(buf);close(fd);return partial;
}

#include <CoreServices/CoreServices.h>
#include <dispatch/dispatch.h>
uint64_t mapCursor(void){return FSEventsGetCurrentEventId();}
typedef struct {
 dispatch_semaphore_t done;
 void (^visit)(const char *);
 int valid;
} Replay;
static void changed(ConstFSEventStreamRef stream,void *ctx,size_t n,void *paths,const FSEventStreamEventFlags flags[],const FSEventStreamEventId ids[]){
 Replay *r=ctx;
 for(size_t i=0;i<n;i++){
 if(flags[i]&(kFSEventStreamEventFlagMustScanSubDirs|kFSEventStreamEventFlagUserDropped|kFSEventStreamEventFlagKernelDropped|kFSEventStreamEventFlagEventIdsWrapped|kFSEventStreamEventFlagRootChanged|kFSEventStreamEventFlagMount|kFSEventStreamEventFlagUnmount))r->valid=0;
 if(flags[i]&kFSEventStreamEventFlagHistoryDone)dispatch_semaphore_signal(r->done);
 else r->visit(((char**)paths)[i]);
 }
}
// Synchronous replay on a background worker. Drain the serial queue before returning.
int mapChanges(const char *path,uint64_t since,void (^visit)(const char *)){
 if(!since || since>mapCursor())return 0;
 CFStringRef root=CFStringCreateWithFileSystemRepresentation(NULL,path);
 if(!root)return 0;
 CFArrayRef roots=CFArrayCreate(NULL,(const void**)&root,1,&kCFTypeArrayCallBacks);
 Replay r={dispatch_semaphore_create(0),visit,1};
 FSEventStreamContext ctx={0,&r,NULL,NULL,NULL};
 FSEventStreamRef s=FSEventStreamCreate(NULL,changed,&ctx,roots,since,0.05,kFSEventStreamCreateFlagFileEvents|kFSEventStreamCreateFlagWatchRoot);
 CFRelease(roots);CFRelease(root);
 int ok=0;
 if(s){
 dispatch_queue_t q=dispatch_queue_create("in.sunnykishan.map.replay",DISPATCH_QUEUE_SERIAL);
 FSEventStreamSetDispatchQueue(s,q);
 if(FSEventStreamStart(s)){
 ok=dispatch_semaphore_wait(r.done,dispatch_time(DISPATCH_TIME_NOW,1500*NSEC_PER_MSEC))==0;
 FSEventStreamStop(s);
 }
 FSEventStreamInvalidate(s);FSEventStreamRelease(s);
 dispatch_sync(q, ^{});dispatch_release(q);
 }
 dispatch_release(r.done);return ok && r.valid;
}
