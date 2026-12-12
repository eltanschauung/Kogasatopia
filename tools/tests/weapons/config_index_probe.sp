// Read-only check against the current config, one definition per frame.
#pragma semicolon 1
#pragma newdecls required
#include <sourcemod>
#include <weapons>
#include <item_indexes>

StringMap expected;
StringMapSnapshot keys;
int mismatches;

public void OnPluginStart()
{
    char path[PLATFORM_MAX_PATH], section[64], name[128], key[12];
    BuildPath(Path_SM, path, sizeof(path), "configs/weapons.cfg");
    KeyValues config = new KeyValues("Weapons");
    if (!config.ImportFromFile(path) || !config.GotoFirstSubKey())
        SetFailState("Cannot read weapons.cfg");

    expected = new StringMap();
    int indices[32];
    do
    {
        config.GetSectionName(section, sizeof(section));
        int count = ItemIndexes_Parse(section, indices, sizeof(indices));
        config.GetString("name", name, sizeof(name), "Unknown Weapon");
        for (int i = 0; i < count; i++)
        {
            IntToString(indices[i], key, sizeof(key));
            expected.SetString(key, name, false);
        }
    }
    while (config.GotoNextKey());
    delete config;
    if (!expected.Size) SetFailState("No numeric item sections");
    keys = expected.Snapshot();
    RequestFrame(CheckIndex, 0);
}

public void CheckIndex(int index)
{
    char key[12] = "-1", name[128], wanted[128], positive[256], neutral[256], negative[256], type[32], classes[128];
    if (index < keys.Length) keys.GetKey(index, key, sizeof(key));
    bool configured = expected.GetString(key, wanted, sizeof(wanted));
    bool found = Weapons_GetWeaponInfo(StringToInt(key), name, sizeof(name), positive, sizeof(positive),
        neutral, sizeof(neutral), negative, sizeof(negative), type, sizeof(type), classes, sizeof(classes));
    if (configured != found || (found && !StrEqual(name, wanted)))
    {
        if (++mismatches <= 3) PrintToServer("[ConfigIndexProbe] Mismatch: %s", key);
    }
    if (index < keys.Length) RequestFrame(CheckIndex, index + 1);
    else PrintToServer("[ConfigIndexProbe] %d definitions and 1 miss, %d failures", index, mismatches);
}
