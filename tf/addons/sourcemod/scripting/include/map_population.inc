#if defined _kogasa_map_population_included
    #endinput
#endif
#define _kogasa_map_population_included

// Map teardown disconnects the whole roster before OnMapEnd. Only commit
// changes that survive to a live frame, coalescing sign-on bursts.
static int s_MapPopulation, s_MapPopulationGeneration;
static bool s_MapPopulationActive, s_MapPopulationPending;

stock int MapPopulation_Start()
{
    s_MapPopulationGeneration++;
    s_MapPopulationActive = true;
    s_MapPopulationPending = false;
    s_MapPopulation = GetClientCount(false);
    return s_MapPopulation;
}

stock void MapPopulation_Changed()
{
    if (!s_MapPopulationActive || s_MapPopulationPending) return;
    s_MapPopulationPending = true;
    RequestFrame(MapPopulation_Refresh, s_MapPopulationGeneration);
}

public void MapPopulation_Refresh(int generation)
{
    if (generation != s_MapPopulationGeneration || !s_MapPopulationActive) return;
    s_MapPopulationPending = false;
    s_MapPopulation = GetClientCount(false);
}

stock int MapPopulation_Finish()
{
    s_MapPopulationActive = false;
    return s_MapPopulation;
}
