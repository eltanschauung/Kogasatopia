// SPDX-License-Identifier: GPL-3.0-or-later
#include "services/hit_attributes.h"
#include <cassert>
#include <algorithm>
#include <chrono>
#include <cstdio>
using namespace weapons_services;

int main() {
    uint8_t code[224]={};
    const uint8_t bytes[]={0xf3,0x0f,0x59,0x40,0x30,0xf3,0x0f,0x2c,0xc0,0x01,0x81,0xa0,7,0,0};
    std::memcpy(code+144,bytes,sizeof(bytes));
    assert(ValidAmmoAccumulator(code,1952));
    assert(!ValidAmmoAccumulator(code,1956));
    code[153]=0;
    assert(!ValidAmmoAccumulator(code,1952));
    assert(!ValidAmmoAccumulator(nullptr,1952));

    int pending=0,reserve=198;
    auto pay=[&](int before) {
        int amount=TakeRefund(pending,before);
        assert(!TakeRefund(pending,before));
        reserve=std::min(200,reserve+amount);
        return amount;
    };
    assert(!pay(0));
    pending=3;
    assert(!pay(3)); // ineligible hit inside another hit
    pending+=1;
    assert(pay(3)==1 && pending==3 && reserve==199);
    assert(pay(0)==3 && pending==0 && reserve==200);
    pending=5;
    assert(pay(0)==5 && pending==0 && reserve==200);
    --reserve;
    assert(!pay(0) && reserve==199);

    DamageInfo info{};
    info.damage=90; info.bonus=60; info.bonusProvider=9; info.crit=2;
    int calls=0;
    float factor=0.5f;
    auto lookup=[&](uint32_t handle,float &out) {
        ++calls; out=factor; return handle==12;
    };
    info.weapon=12;
    ApplyCritDamage(info,lookup); // enum alone is not the critical flag
    info.type=1<<20;
    info.weapon=UINT32_MAX;
    ApplyCritDamage(info,lookup);
    assert(calls==0);
    info.weapon=13;
    ApplyCritDamage(info,lookup);
    assert(info.damage==90 && info.bonus==60 && info.bonusProvider==9);
    info.weapon=12; info.crit=0;
    for(float scale:{0.5f,2.f,1.f,0.f}) {
        factor=scale;
        info.damage=90; info.bonus=60; info.bonusProvider=9;
        ApplyCritDamage(info,lookup);
        assert(info.damage==90*scale && info.damage-info.bonus==30);
        assert(info.bonusProvider==UINT32_MAX && info.crit==0 && info.type==(1<<20));
    }
    assert(calls==5);

    constexpr int n=2000000;
    auto start=std::chrono::steady_clock::now();
    int sum=0;
    for(int i=0;i<n;++i) {
        pending=i%7; info.type=(i%4==0 ? 1<<20 : 0); info.damage=90; info.bonus=60;
        asm volatile("" : "+m"(pending), "+m"(info));
        sum+=TakeRefund(pending,0);
        ApplyCritDamage(info,lookup);
        sum+=int(info.damage);
    }
    auto elapsed=std::chrono::steady_clock::now()-start;
    std::printf("Hit helpers (mock lookup): %.2f ns/iteration, checksum %d\n",
        std::chrono::duration<double,std::nano>(elapsed).count()/n,sum);
}
