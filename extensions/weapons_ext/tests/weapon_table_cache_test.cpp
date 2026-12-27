#include "weapon_table_cache.h"
#include <cassert>
#include <cstdio>
int main() {
    weapons_tables::Cache cache;
    static int keys[4096];
    assert(!cache.lookup(nullptr));
    for(int i=0;i<4096;++i) {
        auto p=&keys[i];
        cache.publish(p,true,false);
        assert(!cache.lookup(p));
        cache.publish(p,(i%2)==0,true);
        assert(cache.lookup(p) && cache.lookup(p)->weapon == ((i%2)==0));
        assert(cache.lookup(p)->ownerOffset==-1);
        cache.lookup(p)->ownerOffset=i;
        if(i && cache.lookup(&keys[i-1]))assert(cache.lookup(&keys[i-1])->ownerOffset==i-1);
    }
    for(int i=0;i<4096;++i) {
        auto row=cache.lookup(&keys[i]);
        assert(!row || (row->ownerOffset==i && row->weapon==(i%2==0)));
    }
    cache.reset();
    for(auto &k:keys)assert(!cache.lookup(&k));
    puts("PASS stable and private tables, collision, stale offset and teardown");
}
