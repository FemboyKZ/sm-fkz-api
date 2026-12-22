/**
 * FKZ API - Cross-server chat
 *
 * Relays public chat between all FKZ servers through the API.
 *
 *   Send:    OnClientSayCommand captures public "say" lines and POSTs them to
 *            /chat/messages. say_team is left local (never relayed).
 *   Receive: a single long-poll GET /chat/stream is kept open against the API.
 *            It returns the instant any server posts a message, we print it,
 *            then immediately re-open the poll. Near-instant, no busy polling.
 *
 * Players choose what they see of it with !crosschat (menu.sp, prefs.sp).
 */

#define CHAT_STREAM_CONNECT_TIMEOUT 30      // s; connect phase only
#define CHAT_STREAM_DEADLINE        35.0    // s; > the API's ~25s park time
#define CHAT_WATCHDOG_INTERVAL      5.0     // s; how often the deadline is checked
#define CHAT_RETRY_DELAY            3.0     // s; backoff after a transport/HTTP error
#define CHAT_MAX_PARSE_FAILURES     3       // unreadable replies tolerated before resyncing

void SetupCrossChat()
{
    RegConsoleCmd("sm_crosschat", Cmd_CrossChat, "Cross-server chat settings, or on/off");
    g_crossChatCookie = new Cookie("fkz_crosschat_muted", "Hide FKZ cross-server chat", CookieAccess_Protected);

    // Cookies for players already connected won't fire OnClientCookiesCached, load them now.
    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsClientInGame(i) && !IsFakeClient(i) && AreClientCookiesCached(i))
            LoadCrossChatPref(i);
    }

    ConnectPrefsDatabase();

    CreateTimer(CHAT_WATCHDOG_INTERVAL, Timer_ChatWatchdog, _, TIMER_REPEAT);

    // Only open the stream if someone's here.
    // An empty/hibernating server holds no connection.
    if (HasHumanPlayers())
        StartChatStream();
}

// True if at least one non-bot player is in game.
// Gates the long-poll so an empty server neither holds a connection nor re-handshakes.
bool HasHumanPlayers()
{
    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsClientInGame(i) && !IsFakeClient(i))
            return true;
    }
    return false;
}

// Resolve this server's public endpoint the same way the status report does.
void GetChatEndpoint(char[] ip, int iplen, int& port)
{
    if (g_serverIp[0] != '\0')
    {
        strcopy(ip, iplen, g_serverIp);
    }
    else
    {
        int hostip = FindConVar("hostip").IntValue;
        FormatEx(ip, iplen, "%d.%d.%d.%d",
                 (hostip >> 24) & 0xFF, (hostip >> 16) & 0xFF,
                 (hostip >> 8) & 0xFF, hostip & 0xFF);
    }
    port = g_serverPort > 0 ? g_serverPort : FindConVar("hostport").IntValue;
}

public Action OnClientSayCommand(int client, const char[] command, const char[] sArgs)
{
    if (g_apiUrl[0] == '\0' || client < 1 || IsFakeClient(client))
        return Plugin_Continue;

    // Relay public chat only, keep team chat local.
    if (!StrEqual(command, "say", false))
        return Plugin_Continue;

    int p = 0;
    while (sArgs[p] == ' ')
        p++;

    // Skip empty lines and command triggers (!cmd / /cmd).
    if (sArgs[p] == '\0' || sArgs[p] == '!' || sArgs[p] == '/')
        return Plugin_Continue;

    SendChatMessage(client, sArgs);
    return Plugin_Continue;
}

void SendChatMessage(int client, const char[] message)
{
    char ip[64];
    int  port;
    GetChatEndpoint(ip, sizeof(ip), port);

    char steamid[32];
    if (IsClientAuthorized(client))
        GetClientAuthId(client, AuthId_SteamID64, steamid, sizeof(steamid));
    else
        steamid[0] = '\0';

    char name[128];
    GetClientName(client, name, sizeof(name));

    JSONObject body = new JSONObject();
    body.SetString("ip", ip);
    body.SetInt("port", port);
    if (steamid[0] != '\0')
        body.SetString("steamid", steamid);
    body.SetString("name", name);
    body.SetString("message", message);
    body.SetBool("muted", g_crossChatMuted[client]);

    JSONArray hiddenGames = new JSONArray();
    for (int i = 0; i < sizeof(gC_ChatGames); i++)
    {
        if (IsCrossChatHidden(client, gC_ChatGames[i]))
            hiddenGames.PushString(gC_ChatGames[i]);
    }
    body.Set("hidden_games", hiddenGames);
    delete hiddenGames;

    FKZ_SendRequest("POST", "/chat/messages", view_as<JSON>(body), OnChatPostResponse, 0);
    delete body;
}

void OnChatPostResponse(HttpRequest http, const char[] body, int statusCode, int bodySize, any value)
{
    if (statusCode != 200)
        LogError("[FKZ] chat POST returned HTTP %d: %.256s", statusCode, body);
}

void StartChatStream()
{
    if (g_apiUrl[0] == '\0' || g_chatStreamActive)
        return;

    char ip[64];
    int  port;
    GetChatEndpoint(ip, sizeof(ip), port);

    char url[1024];
    FormatEx(url, sizeof(url), "%s/chat/stream?after=%d&ip=%s&port=%d",
             g_apiUrl, g_chatCursor, ip, port);

    HttpRequest req    = new HttpRequest(url);
    req.Timeout        = CHAT_STREAM_CONNECT_TIMEOUT;
    req.FollowRedirect = false;

    if (g_tlsCAFile[0] != '\0')
        req.SetTLSCAFile(g_tlsCAFile);
    if (g_apiKey[0] != '\0')
        req.SetBearerAuth(g_apiKey);

    g_chatStreamGen++;

    if (req.Get(OnChatStream, g_chatStreamGen))
    {
        g_chatStreamActive = true;
        g_chatStreamStart  = GetEngineTime();
    }
    else
    {
        delete req;
        ScheduleChatRetry();
    }
}

void OnChatStream(HttpRequest http, const char[] body, int statusCode, int bodySize, any value)
{
    // A poll the watchdog already replaced; its successor owns the stream state now.
    if (value != g_chatStreamGen)
        return;

    g_chatStreamActive = false;

    if (statusCode != 200)
    {
        // 0 = transport error (timeout is expected only past the park window).
        ScheduleChatRetry();
        return;
    }

    if (body[0] != '\0')
    {
        JSON doc = view_as<JSON>(JSON.Parse(body));
        if (doc == null)
        {
            // The cursor only advances on a reply we could read, so an unreadable one comes straight back on the next poll.
            g_chatParseFailures++;
            if (g_chatParseFailures >= CHAT_MAX_PARSE_FAILURES)
            {
                LogError("[FKZ] chat stream unreadable %d times, resyncing cursor", g_chatParseFailures);
                g_chatParseFailures = 0;
                g_chatCursor        = -1;    // handshake past the backlog we cannot parse
            }
            ScheduleChatRetry();
            return;
        }

        g_chatParseFailures = 0;

        // Trust the server's cursor (only one poll is in flight at a time, so replies arrive in order).
        // Adopting it unconditionally lets us recover if the API restarted and reset its cursor below ours.
        // Keep the old cursor if the field is missing, otherwise we'd fall back to 0 and replay the backlog.
        int cursor;
        if (doc.PtrTryGetInt("/cursor", cursor))
            g_chatCursor = cursor;

        int count = doc.PtrGetLength("/messages");
        for (int i = 0; i < count; i++)
        {
            char path[64];
            char alias[64], name[128], message[544];    // API caps a message at 512 bytes; +NUL and slack
            char game[32], steamid[32];

            FormatEx(path, sizeof(path), "/messages/%d/alias", i);
            doc.PtrGetString(path, alias, sizeof(alias));
            FormatEx(path, sizeof(path), "/messages/%d/name", i);
            doc.PtrGetString(path, name, sizeof(name));
            FormatEx(path, sizeof(path), "/messages/%d/message", i);
            doc.PtrGetString(path, message, sizeof(message));
            FormatEx(path, sizeof(path), "/messages/%d/muted", i);
            bool muted = doc.PtrGetBool(path);
            // Try: PtrGetString throws on a null SteamID.
            FormatEx(path, sizeof(path), "/messages/%d/game", i);
            doc.PtrTryGetString(path, game, sizeof(game));
            FormatEx(path, sizeof(path), "/messages/%d/steamid", i);
            doc.PtrTryGetString(path, steamid, sizeof(steamid));

            PrintCrossChat(game, steamid, alias, name, message, muted);
        }
        delete doc;
    }

    // Re-open the poll for the next message, but only while players are here.
    // When the last player leaves, this in-flight poll is the last one.
    if (HasHumanPlayers())
        StartChatStream();
}

public Action Timer_ChatWatchdog(Handle timer, any data)
{
    if (g_chatStreamActive && GetEngineTime() - g_chatStreamStart > CHAT_STREAM_DEADLINE)
    {
        LogError("[FKZ] chat stream stalled past %.0fs, reopening", CHAT_STREAM_DEADLINE);
        g_chatStreamActive = false;    // StartChatStream bumps the generation, orphaning the old callback
        if (HasHumanPlayers())
            StartChatStream();
    }
    return Plugin_Continue;
}

void PrintCrossChat(const char[] game, const char[] steamid, const char[] alias, const char[] name, const char[] message, bool muted)
{
    // A muted sender doesn't see messages from here, so tag their name to warn everyone else that replies won't reach them.
    char line[768];
    if (muted)
        FormatEx(line, sizeof(line), " \x0E[%s]\x01 %s \x02(muted)\x01: %s", alias, name, message);
    else
        FormatEx(line, sizeof(line), " \x0E[%s]\x01 %s\x01: %s", alias, name, message);

    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsClientInGame(i) && !IsFakeClient(i) && !g_crossChatMuted[i]
            && !IsCrossChatHidden(i, game) && !IsCrossChatHidden(i, steamid))
            PrintToChat(i, "%s", line);
    }
}

void ScheduleChatRetry()
{
    if (g_chatRetryTimer != INVALID_HANDLE)
        return;
    g_chatRetryTimer = CreateTimer(CHAT_RETRY_DELAY, Timer_ChatRetry);
}

public Action Timer_ChatRetry(Handle timer, any data)
{
    g_chatRetryTimer = INVALID_HANDLE;
    if (HasHumanPlayers())
        StartChatStream();
    return Plugin_Stop;
}

public Action Cmd_CrossChat(int client, int args)
{
    if (client < 1)
        return Plugin_Handled;

    char arg[8];
    GetCmdArg(1, arg, sizeof(arg));
    bool off = StrEqual(arg, "off", false);
    if (!off && !StrEqual(arg, "on", false))
    {
        ShowCrossChatMenu(client);
        return Plugin_Handled;
    }
    SetCrossChatMuted(client, off);

    if (g_crossChatMuted[client])
        PrintToChat(client, " \x0EFKZ\x08|\x01 Cross-server messages \x02hidden\x01. Type !crosschat on to show.");
    else
        PrintToChat(client, " \x0EFKZ\x08|\x01 Cross-server messages \x04shown\x01.");

    return Plugin_Handled;
}
