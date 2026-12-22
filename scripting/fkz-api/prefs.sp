/**
 * FKZ API - Cross-chat preferences
 *
 * The mute toggle is a cookie, the hidden games and players are rows in the "fkz-api" database.
 */

// Not the CS2 plugin's name, each game keeps its own even in a shared database.
#define HIDDEN_TABLE   "fkz_csgo_crosschat_hidden"
#define DB_RETRY_DELAY 30.0

// Read the stored mute toggle into g_crossChatMuted. Empty cookie means not muted.
void LoadCrossChatPref(int client)
{
    char value[8];
    g_crossChatCookie.Get(client, value, sizeof(value));
    g_crossChatMuted[client] = (value[0] == '1');
}

void SetCrossChatMuted(int client, bool muted)
{
    g_crossChatMuted[client] = muted;
    if (AreClientCookiesCached(client))
        g_crossChatCookie.Set(client, muted ? "1" : "0");
}

bool IsCrossChatHidden(int client, const char[] target)
{
    return g_crossChatHidden[client] != null && g_crossChatHidden[client].ContainsKey(target);
}

void SetCrossChatHidden(int client, const char[] target, const char[] name, bool hidden)
{
    if (g_crossChatHidden[client] == null)
        g_crossChatHidden[client] = new StringMap();

    if (hidden)
        g_crossChatHidden[client].SetString(target, name);
    else
        g_crossChatHidden[client].Remove(target);

    char steamid[32];
    if (g_prefsDb == null || !GetClientAuthId(client, AuthId_SteamID64, steamid, sizeof(steamid)))
        return;

    char query[512];
    if (hidden)
        g_prefsDb.Format(query, sizeof(query), "REPLACE INTO %s (steamid, target, name) VALUES (%s, '%s', '%s')", HIDDEN_TABLE, steamid, target, name);
    else
        g_prefsDb.Format(query, sizeof(query), "DELETE FROM %s WHERE steamid = %s AND target = '%s'", HIDDEN_TABLE, steamid, target);
    g_prefsDb.Query(OnHiddenSaved, query);
}

void OnHiddenSaved(Database db, DBResultSet results, const char[] error, any data)
{
    if (results == null)
        LogError("[FKZ] saving a cross-chat preference failed: %s", error);
}

void LoadCrossChatHidden(int client)
{
    char steamid[32];
    if (g_prefsDb == null || !GetClientAuthId(client, AuthId_SteamID64, steamid, sizeof(steamid)))
        return;

    char query[256];
    g_prefsDb.Format(query, sizeof(query), "SELECT target, name FROM %s WHERE steamid = %s", HIDDEN_TABLE, steamid);
    g_prefsDb.Query(OnHiddenLoaded, query, GetClientUserId(client));
}

void OnHiddenLoaded(Database db, DBResultSet results, const char[] error, any userid)
{
    if (results == null)
    {
        LogError("[FKZ] loading cross-chat preferences failed: %s", error);
        return;
    }

    int client = GetClientOfUserId(userid);
    if (client == 0)
        return;

    if (g_crossChatHidden[client] == null)
        g_crossChatHidden[client] = new StringMap();

    while (results.FetchRow())
    {
        char target[32], name[128];
        results.FetchString(0, target, sizeof(target));
        results.FetchString(1, name, sizeof(name));
        g_crossChatHidden[client].SetString(target, name);
    }
}

void ConnectPrefsDatabase()
{
    if (SQL_CheckConfig("fkz-api"))
    {
        Database.Connect(OnPrefsDatabase, "fkz-api");
        return;
    }

    char     error[256];
    Database db = SQLite_UseDatabase("fkz-api", error, sizeof(error));
    OnPrefsDatabase(db, error, 0);
}

void OnPrefsDatabase(Database db, const char[] error, any data)
{
    if (db == null)
    {
        LogError("[FKZ] cross-chat preferences database: %s", error);
        CreateTimer(DB_RETRY_DELAY, Timer_ConnectPrefs);
        return;
    }

    char driver[16];
    db.Driver.GetIdentifier(driver, sizeof(driver));
    bool mysql = StrEqual(driver, "mysql");
    if (mysql)
        db.SetCharset("utf8mb4");

    char query[512];
    db.Format(query, sizeof(query), "CREATE TABLE IF NOT EXISTS %s (steamid BIGINT NOT NULL, target VARCHAR(32) NOT NULL, " ... "name VARCHAR(64) NOT NULL, PRIMARY KEY (steamid, target))%s", HIDDEN_TABLE, mysql ? " DEFAULT CHARSET=utf8mb4" : "");
    db.Query(OnHiddenTable, query, db);
}

Action Timer_ConnectPrefs(Handle timer, any data)
{
    ConnectPrefsDatabase();
    return Plugin_Stop;
}

void OnHiddenTable(Database db, DBResultSet results, const char[] error, Database opened)
{
    if (results == null)
    {
        delete opened;
        OnPrefsDatabase(null, error, 0);
        return;
    }

    g_prefsDb = opened;
    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsClientConnected(i) && !IsFakeClient(i))
            LoadCrossChatHidden(i);
    }
}
