// A clock sample is taken after 16 game frames. Four and twelve samples
// cover roughly one and three seconds at TF2's 15 ms simulation interval.
// Every measurement uses elapsed wall time rather than simulated time.
// No work proportional to the number of connected clients or map lifetime.
#define CHECKLAG_RATE_STRIDE 16
#define CHECKLAG_RATE_SHORT 4
#define CHECKLAG_RATE_LONG 12

enum struct CheckLagRateWindow
{
    float blocks[CHECKLAG_RATE_LONG];
    int count;
    int cursor;
    float shortSeconds;
    float longSeconds;
    float shortTPS;
    float longTPS;
    float pendingRate;
    int pendingTick;
    int pendingFrames;
    int consecutive;
    // Retain every phase of the one-second target. The parallel 64/192
    // high-resolution windows below avoid long-uptime float quantization.
    float oneSecond[66];
    // A rate-limited alert reports its worst window AND the range of
    // subtarget 66-frame samples that were merged into that notification.
    int lowCount;
    int firstLow;
    int lastLow;
    int oneCount;
    int oneCursor;
    bool oneActive;
    bool primed;
    bool shortReported;
    bool longReported;

    void Consume()
    {
        this.shortReported = this.consecutive > 0;
        this.longReported = true;
        this.lowCount = this.firstLow = this.lastLow = 0;
        this.pendingFrames = 0;
        this.pendingTick = 0;
        this.pendingRate = 0.0;
    }

    void Clear()
    {
        this.primed = false;
        this.shortReported = false;
        this.longReported = false;
        this.oneCount = 0;
        this.oneCursor = 0;
        this.oneActive = false;
        this.count = 0;
        this.cursor = 0;
        this.shortSeconds = 0.0;
        this.longSeconds = 0.0;
        this.shortTPS = 0.0;
        this.longTPS = 0.0;
        this.consecutive = 0;
        this.pendingRate = 0.0;
        this.pendingTick = 0;
        this.lowCount = this.firstLow = this.lastLow = 0;
        this.pendingFrames = 0;
    }
    void Remember(float rate, int tick, int frames)
    {
        if (this.pendingFrames && rate >= this.pendingRate) return;
        this.pendingRate = rate;
        this.pendingTick = tick;
        this.pendingFrames = frames;
    }
    void SampleFrame(float stamp, int tick, float limit)
    {
        float prior = this.oneSecond[this.oneCursor];
        this.oneSecond[this.oneCursor++] = stamp;
        if (this.oneCursor >= sizeof(this.oneSecond)) this.oneCursor = 0;
        if (this.oneCount < sizeof(this.oneSecond))
        {
            this.oneCount++;
            return;
        }
        float elapsed = stamp - prior;
        if (elapsed > limit && elapsed < 60.0)
        {
            if (!this.oneActive || this.pendingFrames)
            {
                if (!this.lowCount) this.firstLow = tick;
                this.lowCount++;
                this.lastLow = tick;
                this.Remember(66.0 / elapsed, tick, 66);
            }
            this.oneActive = true;
        }
        else this.oneActive = false;
    }

    void Add(float elapsed, int tick, float target)
    {
        if (!(elapsed > 0.0 && elapsed <= 60.0))
        {
            this.Clear();
            return;
        }
        int old = this.cursor - CHECKLAG_RATE_SHORT;
        if (old < 0) old += CHECKLAG_RATE_LONG;
        if (this.count >= CHECKLAG_RATE_SHORT) this.shortSeconds -= this.blocks[old];
        if (this.count >= CHECKLAG_RATE_LONG) this.longSeconds -= this.blocks[this.cursor];
        else this.count++;
        this.blocks[this.cursor++] = elapsed;
        this.shortSeconds += elapsed;
        this.longSeconds += elapsed;
        if (this.cursor == CHECKLAG_RATE_LONG)
        {
            this.cursor = 0;
            // Rebase once per rotation to bound rounding error over long maps.
            this.shortSeconds = this.longSeconds = 0.0;
            for (int i = 0; i < CHECKLAG_RATE_LONG; i++)
            {
                this.longSeconds += this.blocks[i];
                if (i >= CHECKLAG_RATE_LONG - CHECKLAG_RATE_SHORT) this.shortSeconds += this.blocks[i];
            }
        }
        if (this.count < CHECKLAG_RATE_SHORT) return;
        int frames = CHECKLAG_RATE_STRIDE * CHECKLAG_RATE_SHORT;
        this.shortTPS = float(frames) / this.shortSeconds;
        if (this.shortTPS < target)
        {
            this.consecutive++;
            // Below 64 at the default threshold, a single window is enough.
            // Require corroboration for small misses close to 66.
            if (!this.shortReported && (this.shortTPS < 64.0 || this.consecutive >= 2))
                this.Remember(this.shortTPS, tick, frames);
        }
        else
        {
            this.consecutive = 0;
            this.shortReported = false;
        }

        if (this.count == CHECKLAG_RATE_LONG)
        {
            frames = CHECKLAG_RATE_STRIDE * CHECKLAG_RATE_LONG;
            this.longTPS = float(frames) / this.longSeconds;
            if (this.longTPS >= target) this.longReported = false;
            else if (!this.longReported) this.Remember(this.longTPS, tick, frames);
        }
    }
}
