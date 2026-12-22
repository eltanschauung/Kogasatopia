// TF2 Linux. Only local, same-UID PCM input, driven by the SourcePawn game frame.
#include "smsdk_ext.h"
#include <ISDKTools.h>
#include <iserver.h>
#include <iclient.h>
#include <inetmessage.h>
#include <inetchannelinfo.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <unistd.h>
#include <errno.h>
#include <time.h>
#include <stdint.h>
#include <zlib.h>

extern "C" {
struct OpusEncoder;
OpusEncoder *opus_encoder_create(int,int,int,int*);
void opus_encoder_destroy(OpusEncoder*);
int opus_encoder_ctl(OpusEncoder*,int,...);
int opus_encode(OpusEncoder*,const int16_t*,int,unsigned char*,int);
}

namespace {
ISDKTools *sdk;
int listener=-1, peer=-1, port=0;
char path[108];
struct timespec stamp;
int64_t nowMs() {
    clock_gettime(CLOCK_MONOTONIC,&stamp);
    return int64_t(stamp.tv_sec)*1000+stamp.tv_nsec/1000000;
}
int64_t lastInput=0, due=0;
unsigned frames=0, sent=0, dropped=0;
OpusEncoder *encoder;
constexpr int samples=480, bytes=samples*2;
int16_t pcm[samples*16];
int used=0;
uint16_t sequence=0;
unsigned char packet[768];
int length=0;
bool silent=true;

class VoiceMessage final : public INetMessage {
    INetChannel *channel=nullptr;
    int speaker;
public:
    explicit VoiceMessage(int slot): speaker(slot) {}
    void SetNetChannel(INetChannel *c) override {channel=c;}
    INetChannel *GetNetChannel() const override {return channel;}
    void SetReliable(bool) override {}
    bool IsReliable() const override {return false;}
    int GetType() const override {return 15;}
    int GetGroup() const override {return INetChannelInfo::VOICE;}
    const char *GetName() const override {return "svc_VoiceData";}
    const char *ToString() const override {return "SourceTV music";}
    size_t GetSize() const override {return sizeof(*this);}
    bool BIncomingMessageForProcessing(double,int) override {return false;}
    bool Process() override {return false;}
    bool ReadFromBuffer(bf_read&) override {return false;}
    bool WriteToBuffer(bf_write& out) override {
        out.WriteUBitLong(GetType(),6);
        out.WriteByte(speaker);
        out.WriteByte(0);
        out.WriteWord(length*8);
        return out.WriteBits(packet,length*8);
    }
};

void disconnect() {
    if (peer!=-1) close(peer);
    peer=-1; used=0; length=0; silent=true; due=0;
}
void shutdownBridge() {
    disconnect();
    if(listener!=-1) {close(listener); unlink(path);}
    listener=-1;
    if(encoder) opus_encoder_destroy(encoder);
    encoder=nullptr;
}

cell_t openBridge(IPluginContext*,const cell_t *args) {
    if(listener!=-1) return port==args[1];
    if(!sdk || !sdk->GetIServer() || args[1]<1 || args[1]>65535) return 0;
    const char *home=getenv("HOME");
    if (!home) return 0;
    char dir[108];
    if(snprintf(dir,sizeof(dir),"%s/.local/state/whale-concert",home)>=int(sizeof(dir))) return 0;
    mkdir(dir,0700);
    struct stat st;
    if(lstat(dir,&st) || !S_ISDIR(st.st_mode) || st.st_uid!=geteuid() || (st.st_mode&077)) return 0;
    sockaddr_un addr={};
    addr.sun_family=AF_UNIX;
    port=args[1];
    if(snprintf(path,sizeof(path),"%s/micspam-%d.sock",dir,port)>=int(sizeof(path))) return 0;
    strcpy(addr.sun_path,path);
    int fd=socket(AF_UNIX,SOCK_STREAM|SOCK_NONBLOCK|SOCK_CLOEXEC,0);
    if(fd<0) return 0;
    if(!lstat(path,&st)) {
        // Reclaim only stale sockets in our private directory.
        if(!S_ISSOCK(st.st_mode) || st.st_uid!=geteuid() ||
           connect(fd,(sockaddr*)&addr,sizeof(addr))==0 || errno!=ECONNREFUSED) {close(fd);return 0;}
        unlink(path);
    }
    if(bind(fd,(sockaddr*)&addr,sizeof(addr))) {close(fd);return 0;}
    listener=fd;
    int err=0;
    encoder=opus_encoder_create(24000,1,2049,&err); // OPUS_APPLICATION_AUDIO
    if(!encoder || opus_encoder_ctl(encoder,4002,48000) || opus_encoder_ctl(encoder,4010,6)
        || listen(listener,1)) {shutdownBridge();return 0;}
    return 1;
}

bool encode(uint32_t account) {
    bool quiet=true;
    for(int i=0;i<samples;i++) if(pcm[i]>1 || pcm[i]<-1) {quiet=false;break;}
    if(quiet && silent) return false;
    if(silent) opus_encoder_ctl(encoder,4028); // OPUS_RESET_STATE
    silent=quiet;
    // Steam voice, 24 kHz mono, 20 ms indexed Opus frame, little endian.
    uint64_t id=0x0110000100000000ULL | account;
    memcpy(packet,&id,8);
    packet[8]=11; packet[9]=0xc0; packet[10]=0x5d; packet[11]=6;
    int n=opus_encode(encoder,pcm,samples,packet+18,sizeof(packet)-22);
    if(n<=0) return false;
    uint16_t block=n+4, size=n;
    memcpy(packet+12,&block,2); memcpy(packet+14,&size,2); memcpy(packet+16,&sequence,2);
    sequence++;
    uint32_t crc=crc32(0,packet,n+18);
    memcpy(packet+n+18,&crc,4);
    length=n+22;
    frames++;
    return true;
}

cell_t pump(IPluginContext*,const cell_t *args) {
    length=0;
    if(listener<0 || !encoder || !args[1]) return 0;
    int64_t now=nowMs();
    int fd=accept4(listener,nullptr,nullptr,SOCK_NONBLOCK|SOCK_CLOEXEC);
    if(fd>=0) {
        struct ucred cred={}; socklen_t sz=sizeof(cred);
        if(getsockopt(fd,SOL_SOCKET,SO_PEERCRED,&cred,&sz) || cred.uid!=geteuid()) close(fd);
        else {disconnect();peer=fd;lastInput=now;}
    }
    if(peer<0) return 0;
    auto buf=reinterpret_cast<unsigned char*>(pcm);
    int count=recv(peer,buf+used,sizeof(pcm)-used,0);
    if(!count || (count<0 && errno!=EAGAIN && errno!=EINTR) || now-lastInput>4000) {
        disconnect(); return 0;
    }
    if(count>0) {used+=count;lastInput=now;}
    if(used>bytes*9) {
        int skip=used/bytes-4;
        dropped+=skip;
        used-=skip*bytes;
        memmove(buf,buf+skip*bytes,used);
    }
    if(!due && used<bytes*3) return 0;
    if(now<due || used<bytes) return 0;
    due=(now-due>80 ? now : due)+20;
    bool ready=encode(args[1]);
    used-=bytes;
    memmove(buf,buf+bytes,used);
    return ready;
}
cell_t deliver(IPluginContext*,const cell_t *args) {
    if(!sdk || !length) return 0;
    IServer *sv=sdk->GetIServer();
    int tv=args[1]-1, to=args[2]-1;
    if(!sv || tv<0 || to<0 || tv>=sv->GetClientCount() || to>=sv->GetClientCount()) return 0;
    auto sender=sv->GetClient(tv);
    auto receiver=sv->GetClient(to);
    if(!sender || !sender->IsHLTV() || !sender->IsConnected() || sender->GetPlayerSlot()!=tv ||
       !receiver || receiver->IsFakeClient() || !receiver->IsActive() ||
       receiver->GetPlayerSlot()!=to || !receiver->IsHearingClient(tv)) return 0;
    VoiceMessage msg(tv);
    if(!receiver->SendNetMsg(msg)) return 0;
    sent++;
    return 1;
}
cell_t stats(IPluginContext*,const cell_t *args) {
    switch(args[1]) {case 0:return peer>=0;case 1:return frames;case 2:return sent;default:return dropped;}
}
cell_t stop(IPluginContext*,const cell_t*) {shutdownBridge();return 0;}
const sp_nativeinfo_t natives[]={
    {"Mic_Open",openBridge},{"Mic_Frame",pump},{"Mic_Send",deliver},{"Mic_Stats",stats},{"Mic_Close",stop},{nullptr,nullptr}
};
class Bridge : public SDKExtension {
public:
    bool SDK_OnLoad(char*,size_t,bool) override {
        sharesys->AddDependency(myself,"sdktools.ext",true,true);
        sharesys->AddNatives(myself,natives);
        return true;
    }
    void SDK_OnAllLoaded() override {SM_GET_LATE_IFACE(SDKTOOLS,sdk);}
    void SDK_OnUnload() override {shutdownBridge();sdk=nullptr;}
};
Bridge bridge;
}
SMEXT_LINK(&bridge);
