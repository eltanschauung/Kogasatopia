#include "../src/extension.cpp"
#include <cmath>
#define CHECK(x) do { if(!(x)) {fprintf(stderr,"FAIL line %d\n",__LINE__);return 1;} } while(0)
int main(){
  int err=0;
  const uint64_t id=0x0130000000000001ULL;
  const CSteamID steam(id);
  CHECK(steam.IsValid() && steam.BGameServerAccount() && !steam.BBlankAnonAccount());
  encoder=opus_encoder_create(24000,1,2049,&err);
  CHECK(configureEncoder());
  int sockets[2];
  CHECK(!socketpair(AF_UNIX,SOCK_STREAM|SOCK_NONBLOCK,0,sockets));
  peer=sockets[0];
  lastInput=1000;
  CHECK(readInput(1000));
  CHECK(write(sockets[1],pcm,bytes)==bytes);
  CHECK(readInput(9000) && used==bytes && lastInput==9000);
  CHECK(longestPumpGap==8000 && longestInputGap==8000);
  CHECK(readInput(17000) && !readInput(39000));
  close(sockets[1]);
  CHECK(!readInput(39001));
  disconnect();
  fprintf(stderr,"PASS map load stall, idle timeout and peer closure\n");
  // 66 Hz game ticks with bursty reads, clock skew and a 100ms SSH stall.
  for(bool mode : {false,true}) for(int skew : {-100,0,100}) {
    compensate=mode;
    disconnect();
    int64_t received=0;
    unsigned before=underruns, drops=dropped;
    int produced=0;
    int64_t start=0, end=0;
    for(int tick=0;tick<66*300;tick++) {
      int64_t now=1000+tick*1000/66;
      if(tick>=1200 && tick<1207) continue; // ~120 ms game-thread stall
      int64_t incoming=(now-1000)*(1000000+skew)/20000000;
      if(tick>=660 && tick<666) incoming=received;
      int n=(incoming-received)*bytes;
      CHECK(used+n<=int(sizeof(queue)));
      memset(reinterpret_cast<unsigned char*>(queue)+used,0,n);
      used+=n; received=incoming;
      if(playout(now)) {
        if(!produced++) start=now;
        end=now;
      }
    }
    CHECK(underruns==before && dropped==drops && produced>=14990);
    double deficit=end-start-(produced-1)*881.0/44.1;
    fprintf(stderr,"compensation=%d skew=%d deficit=%.2fms reserve=%dms\n",mode,skew,deficit,used/48);
    CHECK(mode ? fabs(deficit)<16 : deficit>320 && deficit<360);
    CHECK(used>=bytes*3 && used<=bytes*8);
  }
  disconnect();
  used=bytes*preload;
  CHECK(playout(1000));
  used=0;
  CHECK(playout(1020) && playout(1040) && playout(1060));
  CHECK(!playout(1080) && !due && rebuffers==1);
  used=bytes;
  CHECK(!playout(1100));
  used=bytes*preload;
  CHECK(playout(1200));
  disconnect();
  fprintf(stderr,"PASS 30 min pacing, drift, transport stalls and restart\n");
  // Vary alignment between a desktop track marker and server PCM reads.
  for(int shift : {0,1,237,479}) {
    disconnect();
    unsigned prior=drains;
    int64_t last=0,gap=0;
    for(int tick=0;tick<120;tick++) {
      int64_t now=1000+tick*15;
      if(tick%4!=3) {
        int first=(tick-tick/4)*samples;
        for(int i=0;i<samples;i++) {
          int pos=first+i-25*samples-shift;
          queue[used/2+i]=pos<0 ? 1000 : pos<13*samples ? (pos%2 ? -1 : 1) : 2000;
        }
        used+=bytes;
      }
      if(playout(now) && encode(id)) {
        if(last && now-last>gap) gap=now-last;
        last=now;
      }
    }
    CHECK(drains==prior+1 && gap>=250 && gap<=330 && last>2700);
    fprintf(stderr,"PASS transition offset=%d gap=%lldms\n",shift,(long long)gap);
  }
  disconnect();
  frames=0;
  length=222; // Valid packet bounds for isolated sequence tests.
  Delivery probe={};
  probe.next=65534;
  CHECK(complete(probe,true,1000));
  for(int i=1;i<=3;i++) CHECK(!complete(probe,false,1000+20*i));
  CHECK(prepare(probe,1080) && packetSequence==2);
  CHECK(complete(probe,true,1080) && probe.recovered==3 && probe.next==3);
  for(int i=1;i<=4;i++) CHECK(!complete(probe,false,1080+20*i));
  CHECK(!prepare(probe,1909) && prepare(probe,1910) && packetSequence==3);
  CHECK(complete(probe,true,1910));
  for(int i=1;i<=4;i++) CHECK(!complete(probe,false,1910+20*i));
  CHECK(prepare(probe,2010) && probe.resets==1);
  CHECK(complete(probe,true,2010));
  CHECK(!complete(probe,false,2030));
  CHECK(prepare(probe,5000) && !probe.pending);
  CHECK(probe.failures==12);
  sent=sendFailed=0;
  unsigned expected[32]={};
  for(int j=0;j<66000;j++) {
    for(int i=0;i<samples;i++) pcm[i]=12000*sin(2*M_PI*997*(i+j*samples)/24000.);
    if(j==120) disconnect(); // Publisher reconnect, same listeners.
    CHECK(encode(id) && length==222);
    for(int k=0;k<32;k++){
      // Staggered arrivals and re-entry after a mute. Slot 9 later changes users.
      if(k && (j<k*51 || (j>=2400 && j<3400+k)))continue;
      if(k==9 && j==5000)expected[k]=0;
      Delivery &state=listenerState(k,j>=5000 && k==9 ? 105 : 11+k);
      int64_t now=1000+20*j;
      CHECK(prepare(state,now));
      CHECK(packetSequence==uint16_t(expected[k]));
      VoiceMessage v(32);
      int buffer[512]={};
      bf_write wr(buffer,sizeof(buffer));
      CHECK(v.WriteToBuffer(wr));
      bf_read rd(buffer,sizeof(buffer));
      CHECK(rd.ReadUBitLong(6)==15 && rd.ReadByte()==32 && rd.ReadByte()==0 && rd.ReadWord()==8*length);
      unsigned char check[768];
      rd.ReadBits(check,length*8);
      CHECK(!memcmp(packet,check,length));
      CHECK(!memcmp(check,&id,8));
      CHECK((check[16]+256*check[17])==uint16_t(expected[k]));
      uint32_t crc=crc32(0,check,length-4);
      CHECK(!memcmp(check+length-4,&crc,4));
      bool success=!(j==2000 && k==1);
      CHECK(complete(state,success,now)==success);
      expected[k]++;
      if(k==0 && j<1800)fwrite(check,1,length,stdout);
    }
  }
  CHECK(sendFailed==1 && frames==66000 && expected[0]==66000 && sent>2000000);
  fprintf(stderr,"PASS %u frames, %u sends, %u simulated failure, 32 listeners\n",frames,sent,sendFailed);
  opus_encoder_destroy(encoder);
}
