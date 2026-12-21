// SPDX-License-Identifier: GPL-3.0
// Adapted from Fraeven and Rowedahelicon's Stuck in spectate fix (v1.0).
// https://github.com/rowedahelicon/Stuck-in-spectate-fix/blob/main/teamcatch.sp
// Use TF2 autoteam after queue admission instead of reopening the team panel.
bool TeamCatch_WouldUnbalance(int currentTeam, int requestedTeam) {
    if (!SpecQueue_IsPlayingTeam(requestedTeam) || currentTeam == requestedTeam)
        return false;

    if (g_hMpTeamsUnbalanceLimit == null)
        g_hMpTeamsUnbalanceLimit = FindConVar("mp_teams_unbalance_limit");
    if (g_hMpTeamsUnbalanceLimit == null || g_hMpTeamsUnbalanceLimit.IntValue <= 0)
        return false;

    int other = requestedTeam == view_as<int>(TFTeam_Red)
        ? view_as<int>(TFTeam_Blue) : view_as<int>(TFTeam_Red);
    int joining = GetTeamClientCount(requestedTeam) + 1;
    int opposing = GetTeamClientCount(other) - (currentTeam == other ? 1 : 0);
    return joining - opposing > g_hMpTeamsUnbalanceLimit.IntValue;
}

Action TeamCatch_AutoTeam(int client) {
    // Both native and synthetic autoteam go through the same admission listener.
    FakeClientCommand(client, "autoteam");
    return Plugin_Handled;
}
