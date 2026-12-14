// SPDX-License-Identifier: GPL-3.0-or-later
#pragma once
#include "damage_info.h"

namespace weapons_services {
inline bool ValidAmmoAccumulator(const uint8_t *code,int offset) {
    // Linux x86 ApplyOnHitAttributes: mulss damage, cvttss2si, add [this+disp32],eax.
    constexpr uint8_t accumulation[]={0xf3,0x0f,0x59,0x40,0x30,0xf3,0x0f,0x2c,0xc0,0x01,0x81};
    if(!code || offset<=0 || offset%4) return false;
    for(size_t i=0;i<192;++i) {
        if(std::memcmp(code+i,accumulation,sizeof(accumulation))) continue;
        int displacement;
        std::memcpy(&displacement,code+i+sizeof(accumulation),sizeof(displacement));
        return displacement==offset;
    }
    return false;
}

inline int TakeRefund(int &pending,int before) {
    // Leave enclosing calls' refunds intact. Consume before reentrant GiveAmmo,
    // even if the player's reserve is already full.
    if(before<0 || pending<=before) return 0;
    int amount=pending-before;
    pending=before;
    return amount;
}

template<class Lookup>
inline void ApplyCritDamage(DamageInfo &info,Lookup lookup) {
    constexpr int critical=1<<20;
    if(!(info.type&critical) || !info.weapon || info.weapon==UINT32_MAX) return;
    float multiplier;
    if(!lookup(info.weapon,multiplier)) return;
    // SigMod custom_attributes.cpp, attribute 4421. SetDamageBonus's
    // default provider is a null EHANDLE, including for an identity multiplier.
    float scaled=info.damage*multiplier;
    info.bonus=scaled-(info.damage-info.bonus);
    info.bonusProvider=UINT32_MAX;
    info.damage=scaled;
}
}
