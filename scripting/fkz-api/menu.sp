/**
 * FKZ API - Cross-chat menu
 *
 * !crosschat: which games to show, and who is on the other servers (GET /chat/players) to mute them.
 */

#define SERVER_LIST_KEEP 10.0    // s

JSON  g_serverList;
float g_serverListUntil;    // engine time

void  ShowCrossChatMenu(int client)
{
    Menu menu = new Menu(MenuHandler_CrossChat);
    menu.SetTitle("Cross-server chat\n ");

    AddToggle(menu, "all", "Messages", !g_crossChatMuted[client], ITEMDRAW_DEFAULT);
    for (int i = 0; i < sizeof(gC_ChatGames); i++)
    {
        char text[64];
        FormatEx(text, sizeof(text), "Messages from %s", gC_ChatGameNames[i]);
        AddToggle(menu, gC_ChatGames[i], text, !IsCrossChatHidden(client, gC_ChatGames[i]),
                  g_crossChatMuted[client] ? ITEMDRAW_DISABLED : ITEMDRAW_DEFAULT);
    }
    menu.AddItem("servers", "Players by server");
    menu.AddItem("muted", "Muted players");
    menu.Display(client, MENU_TIME_FOREVER);
}

void AddToggle(Menu menu, const char[] info, const char[] text, bool on, int style)
{
    char display[96];
    FormatEx(display, sizeof(display), "%s - %s", text, on ? "Shown" : "Hidden");
    menu.AddItem(info, display, style);
}

public int MenuHandler_CrossChat(Menu menu, MenuAction action, int client, int item)
{
    if (action == MenuAction_End)
    {
        delete menu;
    }
    else if (action == MenuAction_Select)
    {
        char info[32];
        menu.GetItem(item, info, sizeof(info));

        if (StrEqual(info, "servers"))
        {
            ShowServerList(client);
        }
        else if (StrEqual(info, "muted"))
        {
            ShowMutedPlayers(client);
        }
        else
        {
            if (StrEqual(info, "all"))
                SetCrossChatMuted(client, !g_crossChatMuted[client]);
            else
                SetCrossChatHidden(client, info, "", !IsCrossChatHidden(client, info));
            ShowCrossChatMenu(client);
        }
    }
    return 0;
}

void ShowServerList(int client)
{
    if (GetEngineTime() < g_serverListUntil)
    {
        DisplayServerList(client);
        return;
    }

    char ip[64];
    int  port;
    GetChatEndpoint(ip, sizeof(ip), port);

    char path[128];
    FormatEx(path, sizeof(path), "/chat/players?ip=%s&port=%d", ip, port);
    if (!FKZ_SendRequest("GET", path, null, OnServerList, GetClientUserId(client)))
        PrintToChat(client, " \x0EFKZ\x08|\x01 Could not load the players.");
}

void OnServerList(HttpRequest http, const char[] body, int statusCode, int bodySize, any userid)
{
    JSON doc = statusCode == 200 ? view_as<JSON>(JSON.Parse(body)) : null;
    if (doc != null)
    {
        delete g_serverList;
        g_serverList      = doc;
        g_serverListUntil = GetEngineTime() + SERVER_LIST_KEEP;
    }

    int client = GetClientOfUserId(userid);
    if (client == 0 || !IsClientInGame(client))
        return;

    if (doc != null)
        DisplayServerList(client);
    else
        PrintToChat(client, " \x0EFKZ\x08|\x01 Could not load the players.");
}

void DisplayServerList(int client)
{
    Menu menu = new Menu(MenuHandler_Servers);
    menu.SetTitle("Players by server\n ");
    menu.ExitBackButton = true;

    int count           = g_serverList.PtrGetLength("/servers");
    for (int i = 0; i < count; i++)
    {
        char path[64], alias[65], map[64], display[160];
        FormatEx(path, sizeof(path), "/servers/%d/players", i);
        int players = g_serverList.PtrGetLength(path);
        if (players == 0)
            continue;

        FormatEx(path, sizeof(path), "/servers/%d/alias", i);
        g_serverList.PtrTryGetString(path, alias, sizeof(alias));
        FormatEx(path, sizeof(path), "/servers/%d/map", i);
        g_serverList.PtrTryGetString(path, map, sizeof(map));

        FormatEx(display, sizeof(display), "%s (%d) %s", alias, players, map);
        menu.AddItem(alias, display);
    }
    if (menu.ItemCount == 0)
        menu.AddItem("", "Nobody is on another server", ITEMDRAW_DISABLED);
    menu.Display(client, MENU_TIME_FOREVER);
}

public int MenuHandler_Servers(Menu menu, MenuAction action, int client, int item)
{
    if (action == MenuAction_End)
    {
        delete menu;
    }
    else if (action == MenuAction_Cancel && item == MenuCancel_ExitBack)
    {
        ShowCrossChatMenu(client);
    }
    else if (action == MenuAction_Select)
    {
        char alias[65];
        menu.GetItem(item, alias, sizeof(alias));
        ShowServerPlayers(client, alias);
    }
    return 0;
}

void ShowServerPlayers(int client, const char[] alias)
{
    Menu menu  = NewPlayersMenu(MenuHandler_ServerPlayers, alias);

    // By alias, the list can be another one than the menu was made from.
    int  count = g_serverList.PtrGetLength("/servers");
    for (int i = 0; i < count; i++)
    {
        char path[64], other[65];
        FormatEx(path, sizeof(path), "/servers/%d/alias", i);
        if (!g_serverList.PtrTryGetString(path, other, sizeof(other)) || !StrEqual(other, alias))
            continue;

        FormatEx(path, sizeof(path), "/servers/%d/players", i);
        int players = g_serverList.PtrGetLength(path);
        for (int p = 0; p < players; p++)
        {
            char steamid[32], name[65];
            FormatEx(path, sizeof(path), "/servers/%d/players/%d/steamid", i, p);
            bool known = g_serverList.PtrTryGetString(path, steamid, sizeof(steamid));
            FormatEx(path, sizeof(path), "/servers/%d/players/%d/name", i, p);
            if (known && g_serverList.PtrTryGetString(path, name, sizeof(name)))
                menu.AddItem(steamid, name);
        }
    }
    DisplayPlayersMenu(menu, client, "Nobody is on this server anymore");
}

void ShowMutedPlayers(int client)
{
    Menu menu = NewPlayersMenu(MenuHandler_MutedPlayers, "Muted players");

    if (g_crossChatHidden[client] != null)
    {
        StringMapSnapshot targets = g_crossChatHidden[client].Snapshot();
        for (int i = 0; i < targets.Length; i++)
        {
            char target[32], name[128];
            targets.GetKey(i, target, sizeof(target));
            g_crossChatHidden[client].GetString(target, name, sizeof(name));
            if (!IsChatGame(target))
                menu.AddItem(target, name);
        }
        delete targets;
    }
    DisplayPlayersMenu(menu, client, "No muted players");
}

bool IsChatGame(const char[] target)
{
    for (int i = 0; i < sizeof(gC_ChatGames); i++)
    {
        if (StrEqual(target, gC_ChatGames[i]))
            return true;
    }
    return false;
}

Menu NewPlayersMenu(MenuHandler handler, const char[] title)
{
    Menu menu = new Menu(handler, MENU_ACTIONS_DEFAULT | MenuAction_DisplayItem);
    menu.SetTitle("%s\n ", title);
    menu.ExitBackButton = true;
    return menu;
}

void DisplayPlayersMenu(Menu menu, int client, const char[] empty)
{
    if (menu.ItemCount == 0)
        menu.AddItem("", empty, ITEMDRAW_DISABLED);
    menu.Display(client, MENU_TIME_FOREVER);
}

public int MenuHandler_ServerPlayers(Menu menu, MenuAction action, int client, int item)
{
    if (action == MenuAction_Cancel && item == MenuCancel_ExitBack)
        ShowServerList(client);
    return HandlePlayersMenu(menu, action, client, item);
}

public int MenuHandler_MutedPlayers(Menu menu, MenuAction action, int client, int item)
{
    if (action == MenuAction_Cancel && item == MenuCancel_ExitBack)
        ShowCrossChatMenu(client);
    return HandlePlayersMenu(menu, action, client, item);
}

int HandlePlayersMenu(Menu menu, MenuAction action, int client, int item)
{
    if (action == MenuAction_End)
    {
        // Shown again after a pick. For this action `client` is the end reason.
        if (client != MenuEnd_Selected)
            delete menu;
        return 0;
    }
    if (action != MenuAction_Select && action != MenuAction_DisplayItem)
        return 0;

    char steamid[32], name[128];
    int  style;
    menu.GetItem(item, steamid, sizeof(steamid), style, name, sizeof(name));
    bool muted = IsCrossChatHidden(client, steamid);

    if (action == MenuAction_Select)
    {
        SetCrossChatHidden(client, steamid, name, !muted);
        if (!menu.DisplayAt(client, menu.Selection, MENU_TIME_FOREVER))
            delete menu;
        return 0;
    }

    if (!muted)
        return 0;
    StrCat(name, sizeof(name), " (muted)");
    return RedrawMenuItem(name);
}
