// TF2 Linux. Only local, same-UID PCM input, driven by the SourcePawn game frame.
#include "smsdk_ext.h"
#include <ISDKTools.h>
#include <steam/steamclientpublic.h>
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
int64_t lastInput=0;
// Deadlines in tenths of a 44.1 kHz sample (441 units/ms). Steam decodes
// 882 samples, but TF2's interpolator queues only 881 per voice message.
constexpr int unitsPerMs=441;
int64_t due=0;
bool compensate=true;
unsigned frames=0, sent=0, dropped=0;
unsigned drains=0;
int64_t drainUntil=0;
OpusEncoder *encoder;
constexpr int samples=480, bytes=samples*2;
// Separate the SSH input queue from the fixed-size encoder input.
int16_t queue[samples*48], pcm[samples];
constexpr int preload=6, target=5, maxQueue=18;
unsigned underruns=0, rebuffers=0, lateTicks=0, trimmed=0;
unsigned peak=0, longestInputGap=0, longestPumpGap=0;
int64_t lastPump=0;
int missing=0;
int quietFrames=0;
int used=0;
// TF2 routes by slot, Steam decodes by the ID inside the voice payload.
// Never reuse the publisher's microphone ID or share its sequence space.
uint64_t voiceId=0;
struct Delivery {
    int userId;
    uint16_t next;
    unsigned pending, failures, recovered, resets;
    int64_t lastSuccess, resume, cooldown;
};
Delivery listeners[ABSOLUTE_PLAYER_LIMIT]={};
unsigned sendFailed=0, waitingForId=0;
uint16_t packetSequence=0;
bool stamped=false;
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
    drainUntil=0;
    if (peer!=-1) close(peer);
    peer=-1; used=0; length=0; silent=true; due=0; missing=quietFrames=0; lastPump=0;
}
void shutdownBridge() {
    disconnect();
    if(listener!=-1) {close(listener); unlink(path);}
    listener=-1;
    if(encoder) opus_encoder_destroy(encoder);
    encoder=nullptr;
}

bool configureEncoder() {
    // OPUS_SET_BITRATE, OPUS_SET_COMPLEXITY, OPUS_SET_VBR(false).
    return encoder && !opus_encoder_ctl(encoder,4002,80000)
        && !opus_encoder_ctl(encoder,4010,6) && !opus_encoder_ctl(encoder,4006,0);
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
    if(!configureEncoder()
        || listen(listener,1)) {shutdownBridge();return 0;}
    return 1;
}

bool encode(uint64_t id) {
    bool quiet=true;
    for(int i=0;i<samples;i++) {
        unsigned level=pcm[i]<0 ? -int(pcm[i]) : pcm[i];
        if(level>peak) peak=level;
        if(level>1) quiet=false;
    }
    // Keep the client's playout buffer alive through short silence.
    if(quiet && silent) return false;
    if(quiet) quietFrames++; else quietFrames=0;
    if(silent) opus_encoder_ctl(encoder,4028); // OPUS_RESET_STATE
    silent=quietFrames>=10;
    // Steam voice, 24 kHz mono, 20 ms indexed Opus frame, little endian.
    if(voiceId!=id) {
        voiceId=id;
        memset(listeners,0,sizeof(listeners));
    }
    memcpy(packet,&id,8);
    packet[8]=11; packet[9]=0xc0; packet[10]=0x5d; packet[11]=6;
    int n=opus_encode(encoder,pcm,samples,packet+18,sizeof(packet)-22);
    if(n<=0) return false;
    uint16_t block=n+4, size=n;
    memcpy(packet+12,&block,2); memcpy(packet+14,&size,2);
    length=n+22;
    stamped=false;
    frames++;
    return true;
}

// One Opus encode per frame. Listeners with the same index reuse the CRC.
// Keep continuity across music pauses, opt-outs, and publisher reconnects.
// A new connection reusing an old player slot starts at index zero.
// Only signal short, unintentional gaps. Long jumps would make Steam
// synthesize up to 200 ms even after a deliberate pause or mute.
Delivery &listenerState(int slot, int userId) {
    Delivery &state=listeners[slot];
    if(state.userId!=userId) {state={}; state.userId=userId;}
    return state;
}

bool prepare(Delivery &state, int64_t now) {
    if(now<state.resume) return false;
    if(now-state.lastSuccess>120) state.pending=0;
    uint16_t index=uint16_t(state.next+state.pending);
    if(!stamped || packetSequence!=index) {
        packetSequence=index;
        memcpy(packet+16,&packetSequence,2);
        uint32_t crc=crc32(0,packet,length-4);
        memcpy(packet+length-4,&crc,4);
        stamped=true;
    }
    return true;
}

bool complete(Delivery &state,bool ok,int64_t now) {
    if(!ok) {
        sendFailed++; state.failures++;
        if(state.lastSuccess && now-state.lastSuccess<=120 && ++state.pending>=4) {
            state.pending=0;
            // Drain a persistently starved channel, at most once per minute.
            if(now>=state.cooldown) {
                state.resume=now+750;
                state.cooldown=now+60000;
                state.resets++;
            }
        }
        return false;
    }
    state.recovered+=state.pending;
    state.next=uint16_t(state.next+state.pending+1);
    state.pending=0;
    state.lastSuccess=now;
    sent++;
    return true;
}

uint64_t serverIdentity() {
    const CSteamID *id=engine ? engine->GetGameServerSteamID() : nullptr;
    if(!id || !id->IsValid() || !id->BGameServerAccount() || id->BBlankAnonAccount()) return 0;
    return id->ConvertToUint64();
}

// Run on the server clock. Short transport stalls drain the reserve, not
// the listener's buffer. Smoothly correct for sender/server clock drift.
bool playout(int64_t now) {
    auto buf=reinterpret_cast<unsigned char*>(queue);
    if(used>bytes*maxQueue) {
        int skip=used/bytes-preload;
        dropped+=skip;
        used-=skip*bytes;
        memmove(buf,buf+skip*bytes,used);
    }
    int64_t clock=now*unitsPerMs;
    if(!due) {
        if(used<bytes*preload) return false;
        due=clock;
    }
    if(clock<due) return false;
    // Catch up one frame per tick after brief stalls. Rebase for map loads.
    if(clock-due>160*unitsPerMs) due=clock;
    due+=(compensate ? 881 : 882)*10;
    if(used<bytes) {
        underruns++;
        if(++missing>3) {
            missing=0; due=0; rebuffers++;
            return false;
        }
        // A bounded silence fill preserves timestamps without repeating audio.
        memset(pcm,0,sizeof(pcm));
        return true;
    }
    missing=0;
    // An alternating +/-1 LSB frame marks a track boundary. Recognize either
    // phase, before drift correction interpolates it away. Keep draining PCM
    // without consuming listener sequence numbers.
    if(queue[0]==1 || queue[0]==-1) {
        int i=1;
        while(i<samples && queue[i]==-queue[i-1]) ++i;
        if(i==samples) {
            if(!drainUntil) {
                ++drains;
                drainUntil=now+250;
                silent=true;
                quietFrames=0;
            }
            used-=bytes;
            memmove(buf,buf+bytes,used);
            return false;
        }
    }
    if(drainUntil) {
        if(now<drainUntil) {
            due=drainUntil*unitsPerMs;
            return false;
        }
        drainUntil=0;
    }
    // Deadband for normal 20ms batching. Never change speed by more than
    // one sample per frame (~0.21%). Carry partial reads to the next tick.
    int take=samples;
    if(used<(compensate ? target+1 : target-1)*bytes) take--;
    else if(used>(target+2)*bytes) take++;
    if(take==samples) memcpy(pcm,queue,bytes);
    else {
        trimmed++;
        for(int i=0;i<samples;i++) {
            int pos=i*take, j=pos/samples, frac=pos%samples;
            pcm[i]=(queue[j]*(samples-frac)+queue[j+1]*frac)/samples;
        }
    }
    used-=take*2;
    memmove(buf,buf+take*2,used);
    return true;
}

// The game thread stops calling pump during map loads. A successful read
// after a long pause is evidence of a live publisher, not a timeout.
bool readInput(int64_t now) {
    if(lastPump && now-lastPump>80) lateTicks++;
    if(lastPump && now-lastPump>longestPumpGap) longestPumpGap=now-lastPump;
    lastPump=now;
    auto buf=reinterpret_cast<unsigned char*>(queue);
    int count=recv(peer,buf+used,sizeof(queue)-used,0);
    if(count>0) {
        if(now-lastInput>longestInputGap) longestInputGap=now-lastInput;
        used+=count;
        lastInput=now;
        return true;
    }
    return count<0 && (errno==EAGAIN || errno==EINTR) && now-lastInput<30000;
}

cell_t pump(IPluginContext*,const cell_t *args) {
    length=0;
    compensate=args[0]<2 || args[2]!=0;
    if(listener<0 || !encoder || !args[1]) return 0;
    int64_t now=nowMs();
    int fd=accept4(listener,nullptr,nullptr,SOCK_NONBLOCK|SOCK_CLOEXEC);
    if(fd>=0) {
        struct ucred cred={}; socklen_t sz=sizeof(cred);
        if(getsockopt(fd,SOL_SOCKET,SO_PEERCRED,&cred,&sz) || cred.uid!=geteuid()) close(fd);
        else {disconnect();peer=fd;lastInput=now;}
    }
    if(peer<0) return 0;
    if(!readInput(now)) {disconnect(); return 0;}
    if(!playout(now)) return 0;
    const uint64_t id=serverIdentity();
    if(!id) waitingForId++;
    return id && encode(id);
}
cell_t deliver(IPluginContext*,const cell_t *args) {
    if(!sdk || !length) return 0;
    IServer *sv=sdk->GetIServer();
    int tv=args[1]-1, to=args[2]-1;
    if(!sv || tv<0 || to<0 || to>=ABSOLUTE_PLAYER_LIMIT || tv>=sv->GetClientCount() || to>=sv->GetClientCount()) return 0;
    auto sender=sv->GetClient(tv);
    auto receiver=sv->GetClient(to);
    if(!sender || !sender->IsHLTV() || !sender->IsConnected() || sender->GetPlayerSlot()!=tv ||
       !receiver || receiver->IsFakeClient() || !receiver->IsActive() ||
       receiver->GetPlayerSlot()!=to || !receiver->IsHearingClient(tv)) return 0;
    Delivery &state=listenerState(to,receiver->GetUserID());
    const int64_t now=nowMs();
    if(!prepare(state,now)) return 0;
    VoiceMessage msg(tv);
    return complete(state,receiver->SendNetMsg(msg),now);
}
cell_t stats(IPluginContext*,const cell_t *args) {
    if(args[0]>=3 && args[2]>0 && args[2]<=ABSOLUTE_PLAYER_LIMIT) {
        const Delivery &s=listeners[args[2]-1];
        if(s.userId!=args[3]) return 0;
        switch(args[1]) {
            case 12:return s.failures;
            case 13:return s.recovered;
            case 14:return s.resets;
            default:return 0;
        }
    }
    // Window maxima are consumed only by the telemetry timer.
    if(args[1]>=15 && args[1]<=17) {
        unsigned &counter=args[1]==15 ? peak : (args[1]==16 ? longestInputGap : longestPumpGap);
        unsigned value=counter;
        counter=0;
        return value;
    }
    switch(args[1]) {case 0:return peer>=0;case 1:return frames;case 2:return sent;
        case 3:return dropped;case 4:return sendFailed;case 5:return waitingForId;
        case 6:return serverIdentity()!=0;case 7:return underruns;case 8:return rebuffers;
        case 9:return lateTicks;case 10:return used/48;case 11:return trimmed;
        case 18:return drains;default:return 0;}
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
