// TF2 may replace both attacker and inflictor before player_death. Only
// trust the original damage source, never a generic "world" death notice.
bool IsStageHazardDamage(int victim, int attacker, int inflictor, int bits, int custom)
{
	if (attacker == victim || inflictor == victim || (bits & DMG_FALL)
		|| custom == TF_CUSTOM_SUICIDE)
		return false;

	if (custom == TF_CUSTOM_TRIGGER_HURT || custom == TF_CUSTOM_CROC)
		return true;

	if (inflictor <= MaxClients || !IsValidEntity(inflictor))
		return false;

	char source[64];
	GetEntityClassname(inflictor, source, sizeof(source));
	// Saw blades and lethal pits commonly use a separate hurt volume.
	if (StrEqual(source, "trigger_hurt") || StrEqual(source, "point_hurt")
		|| StrEqual(source, "func_rotating") || StrEqual(source, "func_tracktrain")
		|| StrEqual(source, "func_train") || StrEqual(source, "func_tanktrain"))
		return true;

	return (bits & DMG_CRUSH) != 0
		&& (StrEqual(source, "func_door") || StrEqual(source, "func_door_rotating")
			|| StrEqual(source, "func_movelinear") || StrEqual(source, "func_brush"));
}
