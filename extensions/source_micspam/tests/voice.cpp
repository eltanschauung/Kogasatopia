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
  // 66 Hz game ticks with bursty reads, clock skew and a 100ms SSH stall.
  for(int skew : {-100,0,100}) {
    disconnect();
    int64_t received=0;
    unsigned before=underruns, drops=dropped;
    int produced=0;
    for(int tick=0;tick<66*300;tick++) {
      int64_t now=1000+tick*1000/66;
      int64_t incoming=(now-1000)*(1000000+skew)/20000000;
      if(tick>=660 && tick<666) incoming=received;
      int n=(incoming-received)*bytes;
      CHECK(used+n<=int(sizeof(queue)));
      memset(reinterpret_cast<unsigned char*>(queue)+used,0,n);
      used+=n; received=incoming;
      if(playout(now)) produced++;
    }
    CHECK(underruns==before && dropped==drops && produced>=14990);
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
  fprintf(stderr,"PASS 15 min pacing, drift, transport stalls and restart\n");
  unsigned expected[32]={};
  for(int j=0;j<66000;j++) {
    for(int i=0;i<samples;i++) pcm[i]=12000*sin(2*M_PI*997*(i+j*samples)/24000.);
    if(j==120) disconnect(); // Publisher reconnect, same listeners.
    CHECK(encode(id) && length==222);
    for(int k=0;k<32;k++){
      // Staggered arrivals and re-entry after a mute. Slot 9 later changes users.
      if(k && (j<k*51 || (j>=2400 && j<3400+k)))continue;
      if(k==9 && j==5000)expected[k]=0;
      Delivery &state=prepare(k,j>=5000 && k==9 ? 105 : 11+k);
      CHECK(state.next==uint16_t(expected[k]));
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
      CHECK(complete(state,success)==success);
      if(success)expected[k]++;
      if(k==0 && j<1800)fwrite(check,1,length,stdout);
    }
  }
  CHECK(sendFailed==1 && frames==66000 && expected[0]==66000 && sent>2000000);
  fprintf(stderr,"PASS %u frames, %u sends, %u simulated failure, 32 listeners\n",frames,sent,sendFailed);
  opus_encoder_destroy(encoder);
}
