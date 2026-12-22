/**
 * FKZ API - Global state
 *
 * Shared config, cached server info and per-client tracking data.
 * Included first so all globals are declared before any function uses them.
 */

char  g_apiUrl[256];
char  g_apiKey[256];
char  g_serverIp[64];
char  g_tlsCAFile[PLATFORM_MAX_PATH];
int   g_serverPort;
float g_interval = 10.0;
int   g_failCount;

enum struct GokzData
{
    char  mode[MODE_NAME_LEN];
    bool  timerRunning;
    bool  paused;
    float time;
    int   course;
    int   teleports;
}

GokzData g_gokzData[MAXPLAYERS + 1];
float    g_connectTime[MAXPLAYERS + 1];

float    g_modePlaytime[MAXPLAYERS + 1][MODE_COUNT];
float    g_lastModeSample[MAXPLAYERS + 1];
int      g_currentMode[MAXPLAYERS + 1];

// GOKZ mode index -> API playtime_modes key.
char     gC_ModeApiKeys[MODE_COUNT][] = {
    "kz_vanilla",
    "kz_simple",
    "kz_timer"
};

Handle    g_reportTimer = INVALID_HANDLE;
char      g_osName[16];
int       g_successCount;

// Cross-server chat relay
int       g_chatCursor = -1;      // last relay id seen (-1 = needs handshake)
bool      g_chatStreamActive;     // a long-poll request is in flight
int       g_chatStreamGen;        // bumped per poll; orphans callbacks the watchdog gave up on
float     g_chatStreamStart;      // engine time the in-flight poll was opened
int       g_chatParseFailures;    // consecutive replies we could not read
Handle    g_chatRetryTimer = INVALID_HANDLE;
bool      g_crossChatMuted[MAXPLAYERS + 1];
Cookie    g_crossChatCookie;                    // persists the per-player mute toggle
StringMap g_crossChatHidden[MAXPLAYERS + 1];    // game or SteamID64 -> the player's name when muted
Database  g_prefsDb;                            // null until its table exists

// As the API names them.
char      gC_ChatGames[][]     = { "csgo", "counterstrike2" };
char      gC_ChatGameNames[][] = { "CS:GO", "CS2" };

char      g_cachedHostname[256];
char      g_cachedVersion[256];
char      g_cachedMMVersion[64];
int       g_cachedTickrate;
bool      g_cachedSecure;
bool      g_cachedSecureAvailable;
JSONArray g_cachedPlugins = null;
