#if defined _membership_votes_included
    #endinput
#endif
#define _membership_votes_included

// Optional membership provider. Never use this for permissions or nominations.
native int Membership_GetVoteLevel(int client);

stock int Membership_EffectiveVoteLevel(int client, int manual)
{
    if (manual < 0 || manual >= 2
        || GetFeatureStatus(FeatureType_Native, "Membership_GetVoteLevel") != FeatureStatus_Available)
        return manual;

    int subscriber = Membership_GetVoteLevel(client);
    return subscriber > manual && subscriber <= 2 ? subscriber : manual;
}
