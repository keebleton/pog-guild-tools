-- PogRaid headless tests. Run via run_tests.py.
local ADDON_DIR = ...
local results = { pass = 0, fail = 0, failures = {} }

local function check(cond, name)
    if cond then
        results.pass = results.pass + 1
    else
        results.fail = results.fail + 1
        table.insert(results.failures, name)
    end
end

local function near(a, b, eps) return math.abs(a - b) <= (eps or 1e-6) end

local function lastPrint()
    return STUB.printed[#STUB.printed] or ""
end

local function printedContains(s)
    for _, m in ipairs(STUB.printed) do
        if m:find(s, 1, true) then return true end
    end
    return false
end

-- Load the addon in .toc order --------------------------------------------
local ns = {}
local toc = {}
for line in io.lines(ADDON_DIR .. "/PogRaid.toc") do
    if line:match("%.lua$") then toc[#toc + 1] = line end
end
for _, file in ipairs(toc) do
    local chunk = assert(loadfile(ADDON_DIR .. "/" .. file))
    chunk("PogRaid", ns)
end
ns.DEV = nil -- (the tests run a release build; the dev build has its own checks)
-- Several pop-ups can be up at once (0.20.9). Most checks here are about one pop-up and what it says, so they
-- run with room for one; "stack:" has the checks for several.
check(ns.GroupToast.STACK == 3 and ns.GroupToast.GAP == 4, "stack: three pop-ups at once, 4 apart")
ns.GroupToast.STACK = 1
-- A tab is only ever shown in the open window (/pog and the tabs see to that). The tests go straight to
-- ShowTab, so here it opens the window too: pages refresh themselves only while they are really on screen
-- (IsVisible), and a test that wants the window closed hides it.
do
    local showTab = ns.Editor.ShowTab
    ns.Editor.ShowTab = function(self, key)
        showTab(self, key)
        if not self.frame:IsShown() then self.frame:Show() end
    end
end
STUB.Fire("ADDON_LOADED", "PogRaid")
STUB.Fire("PLAYER_LOGIN")

check(ns.db ~= nil and #ns.db.order == 1, "load: first board created")
check(STUB.prefix == "PogRaid", "load: addon prefix registered")
check(SlashCmdList.POGRAID ~= nil, "load: slash command registered")
check(ns.On("NOT_A_REAL_EVENT", function() end) == false, "events: unknown event fails quietly")
do
    local title
    for line in io.lines(ADDON_DIR .. "/PogRaid.toc") do title = title or line:match("^## Title: (.+)$") end
    ns.Print("hello")
    check(title == "Pog Guild Tools" and STUB.printed[#STUB.printed] == "|cff66ccffPog Guild Tools|r: hello",
        "name: Pog Guild Tools in the AddOns list and in chat")
end

-- Codec ---------------------------------------------------------------------
local Codec = ns.Codec
do
    local board = {
        name = "Boss; 100% | hard", map = 2001, zoom = 2.5, cx = 0.31, cy = 0.62,
        items = {
            { t = "mark", i = 8, x = 0.1, y = 0.2 },
            { t = "dot", name = "Jake", class = "HUNTER", x = 0.5, y = 0.5 },
            { t = "dot", name = "Nameless", x = 0.9, y = 0.9 },
            { t = "group", g = "H", x = 0.25, y = 0.75 },
            { t = "arrow", c = 3, x1 = 0, y1 = 0, x2 = 1, y2 = 1 },
            { t = "circle", c = 1, x = 0.4, y = 0.4, r = 0.12 },
            { t = "text", c = 2, x = 0.6, y = 0.3, s = "Soak;here %20 |cffff0000x" },
        },
    }
    local s = Codec.Encode(board)
    check(not s:find("|", 1, true), "codec: no pipe characters on the wire")
    local out = assert(Codec.Decode(s))
    check(out.name == "Boss; 100% / hard", "codec: name escapes round trip")
    check(out.map == 2001 and near(out.zoom, 2.5) and near(out.cx, 0.31, 1 / 4095) and near(out.cy, 0.62, 1 / 4095),
        "codec: header round trip")
    check(#out.items == 7, "codec: all items decode")
    local m = out.items[1]
    check(m.t == "mark" and m.i == 8 and near(m.x, 0.1, 1 / 4095) and near(m.y, 0.2, 1 / 4095), "codec: marker")
    check(out.items[2].class == "HUNTER" and out.items[2].name == "Jake", "codec: player dot with class")
    check(out.items[3].class == nil and out.items[3].name == "Nameless", "codec: player dot without class")
    check(out.items[4].t == "group" and out.items[4].g == "H", "codec: group dot")
    local a = out.items[5]
    check(a.t == "arrow" and a.c == 3 and a.x1 == 0 and a.y2 == 1, "codec: arrow")
    local c = out.items[6]
    check(c.t == "circle" and near(c.r, 0.12, 1 / 4095), "codec: circle")
    check(out.items[7].s == "Soak;here %20 /cffff0000x", "codec: text escapes round trip, pipes neutralised")

    check(Codec.Decode("nope") == nil, "codec: rejects unknown format")
    check(Codec.Decode("KR1;0;100") == nil, "codec: rejects truncated header")
    local junk = assert(Codec.Decode("KR1;0;100;gAgA;X;M9AAAA;Zzz;A1AAAA;M1AAAA"))
    check(#junk.items == 1 and junk.items[1].i == 1, "codec: drops invalid items, keeps valid ones")
    check(junk.map == nil, "codec: map 0 means blank board")

    local many = { name = "Big", items = {} }
    for i = 1, 200 do many.items[i] = { t = "mark", i = 1, x = 0.5, y = 0.5 } end
    check(#Codec.Decode(Codec.Encode(many)).items == Codec.MAX_ITEMS, "codec: item cap enforced")
    check(Codec.CleanText("a\nb\tc", 60) == "a b c", "codec: control characters stripped")
end

-- Canvas layout ---------------------------------------------------------------
do
    local c = ns.CreateCanvas(UIParent, 600, 400)
    c.frame:SetPoint("TOPLEFT", UIParent, "TOPLEFT", 100, -100)
    c:SetMap(1453)
    check(c.hasArt and c.numTiles == 12, "canvas: 4x3 tiles for a 1002x668 map")
    check(near(c.mw, 600, 1e-6) and near(c.mh, 600 * 668 / 1002, 1e-6), "canvas: zoom 1 fits map width")
    check(near(c.oy, (400 - c.mh) / 2, 1e-6), "canvas: letterboxed map is centred vertically")
    local wide = ns.CreateCanvas(UIParent, 800, 400)
    wide:SetMap(1453)
    check(near(wide.mh, 400, 1e-6) and near(wide.ox, (800 - wide.mw) / 2, 1e-6) and wide.ox > 0,
        "canvas: pillarboxed map is centred horizontally")
    -- zoom around a point keeps it under the cursor
    local nx, ny = 0.3, 0.6
    local sx, sy = c.ox + nx * c.mw, c.oy + ny * c.mh
    c:ZoomAt(2, nx, ny)
    check(c.zoom > 1.5, "canvas: wheel zooms in")
    check(near(c.ox + nx * c.mw, sx, 1e-6) and near(c.oy + ny * c.mh, sy, 1e-6), "canvas: zoom keeps the cursor point fixed")
    c:Pan(10000, -10000)
    check(near(c.ox, 0) and near(c.oy, 0), "canvas: pan clamps at the map's top-left edge")
    c:SetMap(nil)
    check(not c.hasArt and #c.gridLines > 0, "canvas: blank board draws a grid")
    c:SetView(1, 0.5, 0.5)
    c:SetItems({
        { t = "mark", i = 1, x = 0.5, y = 0.5 },
        { t = "arrow", c = 1, x1 = 0.1, y1 = 0.1, x2 = 0.3, y2 = 0.1 },
        { t = "circle", c = 2, x = 0.8, y = 0.5, r = 0.1 },
    })
    check(c:HitTest(0.5, 0.5) == 1, "canvas: hit marker")
    check(c:HitTest(0.2, 0.1) == 2, "canvas: hit arrow shaft")
    check(c:HitTest(0.9, 0.5) == 3, "canvas: hit circle edge")
    check(c:HitTest(0.8, 0.5) == 3, "canvas: hit circle centre")
    check(c:HitTest(0.83, 0.45) == 3, "canvas: hit anywhere inside a circle")
    check(c:HitTest(0.65, 0.2) == nil, "canvas: miss on empty space")
    -- a marker drawn before a circle, sitting inside it, still wins
    c:SetItems({
        { t = "mark", i = 1, x = 0.5, y = 0.5 },
        { t = "circle", c = 1, x = 0.5, y = 0.5, r = 0.2 },
        { t = "circle", c = 2, x = 0.55, y = 0.5, r = 0.05 },
    })
    check(c:HitTest(0.5, 0.5) == 1, "canvas: marker inside a circle beats the circle")
    check(c:HitTest(0.56, 0.5) == 3, "canvas: smaller of two overlapping circles wins")
    check(c:HitTest(0.4, 0.5) == 2, "canvas: big circle still hit outside the small one")
    local function shown(pool)
        local n = 0
        for i = 1, #pool do if pool[i]:IsShown() then n = n + 1 end end
        return n
    end
    check(shown(c.pools.line) > 16, "canvas: circle outlines drawn")
    c:SetItems({ { t = "mark", i = 1, x = 0.5, y = 0.5 } })
    check(shown(c.pools.line) == 0 and shown(c.pools.tex) == 1, "canvas: deleted circles leave nothing behind")
    c:SetHighlight("Jake", nil)
    c:SetItems({ { t = "dot", name = "Jake", class = "HUNTER", x = 0.5, y = 0.5 } })
    check(#c.pulsing == 1 and c.frame.__scripts.OnUpdate ~= nil, "canvas: own dot pulses")
    c:SetItems({})
    check(c.frame.__scripts.OnUpdate == nil, "canvas: pulse stops when nothing to highlight")
end

-- Solo send: board goes to yourself and opens the viewer -----------------------
local Editor, Viewer, Comm = ns.Editor, ns.Viewer, ns.Comm
do
    SlashCmdList.POGRAID("")
    check(PogRaidEditor and PogRaidEditor:IsShown() and Editor.currentTab == "home", "window: /pog opens on Home")
    SlashCmdList.POGRAID("boards")
    check(Editor.currentTab == "boards", "window: /pog boards switches tab")
    local b = ns.db.boards[Editor.id]
    b.items = { { t = "mark", i = 2, x = 0.5, y = 0.5 } }
    Editor.canvas:SetItems(b.items)
    Editor:SendCurrent()
    check(#STUB.sent == 1 and STUB.sent[1].channel == "WHISPER" and STUB.sent[1].target == "Jake", "send: solo sends a self whisper")
    STUB.Deliver("Jake-Realm")
    check(PogRaidViewer and PogRaidViewer:IsShown(), "viewer: solo test opens the viewer")
    check(#Viewer.canvas.items == 1 and Viewer.canvas.items[1].i == 2, "viewer: shows the sent items")
    PogRaidViewer:Hide()
end

-- Chunking, out-of-order and duplicate chunks ------------------------------------
do
    local big = { name = "Big", items = {} }
    for i = 1, 60 do big.items[i] = { t = "text", c = 5, x = i / 60, y = 0.5, s = ("label number %02d"):format(i) } end
    local ok, channel, parts = Comm.SendBoard(big)
    check(ok and parts > 3 and #STUB.sent == parts, "comm: large board splits into chunks")
    local order = {}
    for i = parts, 1, -1 do order[#order + 1] = i end
    order[#order + 1] = 1 -- duplicate of the first chunk, must be ignored
    STUB.Deliver("Jake-Realm", order)
    check(PogRaidViewer:IsShown() and #Viewer.canvas.items == 60, "comm: chunks reassemble out of order")
    PogRaidViewer:Hide()
end

-- Trust: raid boards only from leader/assistants ----------------------------------
do
    STUB.roster = {
        { name = "Jake", rank = 2, class = "HUNTER" },
        { name = "Mira-OtherRealm", rank = 1, class = "MAGE" },
        { name = "Bob", rank = 0, class = "WARRIOR" },
    }
    Comm.SendBoard({ name = "From Bob", items = {} })
    check(STUB.sent[1].channel == "RAID", "comm: raid channel when in raid")
    STUB.Deliver("Bob-Realm")
    check(not PogRaidViewer:IsShown(), "trust: board from a regular member is ignored")
    Comm.SendBoard({ name = "From Mira", items = {} })
    STUB.Deliver("Mira-OtherRealm")
    check(PogRaidViewer:IsShown() and Viewer.title:GetText() == "From Mira", "trust: board from an assistant is shown")
    check(Viewer.from:GetText() == "from Mira", "viewer: shows who sent it")
    -- close from someone else does nothing, close from Mira closes it
    Comm.Send("X", "RAID")
    STUB.Deliver("Bob-Realm")
    check(PogRaidViewer:IsShown(), "trust: close from a regular member is ignored")
    Comm.Send("X", "RAID")
    STUB.Deliver("Mira-OtherRealm")
    check(not PogRaidViewer:IsShown(), "viewer: close on raid hides it")
    -- our own RAID echo does not pop the viewer
    Comm.SendBoard({ name = "Echo", items = {} })
    STUB.Deliver("Jake-Realm")
    check(not PogRaidViewer:IsShown(), "comm: own raid echo does not open the viewer")
end

-- Restricted messaging: queue and send later ----------------------------------------
do
    STUB.printed = {}
    STUB.restricted = true
    Comm.SendBoard({ name = "Held", items = { { t = "mark", i = 1, x = 0.5, y = 0.5 } } })
    check(#STUB.sent == 0 and Comm.QueueLength() == 1, "lockdown: nothing sent while restricted")
    check(printedContains("locked"), "lockdown: player is told the board is waiting")
    STUB.Advance(1)
    STUB.Advance(1)
    check(#STUB.sent == 0, "lockdown: still holding")
    STUB.restricted = false
    STUB.Advance(1)
    check(#STUB.sent == 1 and Comm.QueueLength() == 0, "lockdown: sends once unlocked")
    check(printedContains("unlocked"), "lockdown: player is told it went out")
    STUB.sent = {}

    STUB.throttleNext = 1
    Comm.SendBoard({ name = "Throttled", items = {} })
    check(#STUB.sent == 0 and Comm.QueueLength() == 1, "throttle: first attempt throttled")
    STUB.Advance(1)
    check(#STUB.sent == 1, "throttle: retried after a second")
    STUB.sent = {}

    -- guild sync waits behind a raid plan and keeps a few sends in reserve
    STUB.Advance(20)
    STUB.realThrottle, STUB.allowance, STUB.allowanceAt = true, 10, STUB.now
    Comm.SendChunked("Y", ("x"):rep(240 * 12), "GUILD", nil, true)
    local bulkSent = #STUB.sent
    check(bulkSent == Comm.ALLOWANCE - Comm.RESERVE, "priority: background sync leaves a reserve (" .. bulkSent .. ")")
    Comm.SendBoard({ name = "Urgent", items = {} }, "RAID")
    check(#STUB.sent == bulkSent + 1 and STUB.sent[#STUB.sent].text:sub(1, 1) == "B", "priority: a raid plan goes straight out")
    for _ = 1, 30 do STUB.Advance(1) end
    check(#STUB.sent == 13 and Comm.QueueLength() == 0, "priority: background sync finishes at the client's pace")
    STUB.realThrottle, STUB.allowance, STUB.allowanceAt = false, nil, nil
    STUB.sent = {}
end

-- Raid check ---------------------------------------------------------------------------
do
    STUB.printed = {}
    Comm.CheckRaid()
    check(STUB.sent[1].text == "Q", "check: query sent")
    STUB.sent = {}
    STUB.Fire("CHAT_MSG_ADDON", "PogRaid", "R0.1.0", "WHISPER", "Mira-OtherRealm")
    STUB.Advance(3)
    check(printedContains("has it (2): ") and printedContains("missing (1): Bob"), "check: reports who is missing")
    -- answering someone else's query
    STUB.Fire("CHAT_MSG_ADDON", "PogRaid", "Q", "RAID", "Mira-OtherRealm")
    check(STUB.sent[1] and STUB.sent[1].text == "R" .. ns.VERSION and STUB.sent[1].target == "Mira-OtherRealm", "check: replies to others")
    STUB.sent = {}
    STUB.roster = nil
end

-- Editor interaction ----------------------------------------------------------------------
do
    local c = Editor.canvas
    local b = ns.db.boards[Editor.id]
    Editor:SetMap(1453)
    b.items = {}
    c:SetItems(b.items)
    local function cursorAt(nx, ny)
        STUB.cursorX = c.map:GetLeft() + nx * c.mw
        STUB.cursorY = c.map:GetTop() - ny * c.mh
    end
    local function click(button, nx, ny)
        cursorAt(nx, ny)
        STUB.mouseDown[button] = true
        STUB.Script(c.frame, "OnMouseDown", button)
        STUB.mouseDown[button] = false
        STUB.Script(c.frame, "OnMouseUp", button)
    end
    local function drag(button, x1, y1, x2, y2)
        cursorAt(x1, y1)
        STUB.mouseDown[button] = true
        STUB.Script(c.frame, "OnMouseDown", button)
        cursorAt(x2, y2)
        STUB.Script(Editor.frame, "OnUpdate")
        STUB.mouseDown[button] = false
        STUB.Script(c.frame, "OnMouseUp", button)
    end

    Editor:SetTool("mark")
    Editor.markIcon = 7
    click("LeftButton", 0.25, 0.4)
    check(#b.items == 1 and b.items[1].i == 7 and near(b.items[1].x, 0.25, 1e-9) and near(b.items[1].y, 0.4, 1e-9),
        "editor: marker lands where clicked")

    Editor:SetTool("arrow")
    Editor.color = 4
    drag("LeftButton", 0.1, 0.1, 0.5, 0.2)
    local a = b.items[2]
    check(a and a.t == "arrow" and a.c == 4 and near(a.x2, 0.5, 1e-9), "editor: arrow drawn by dragging")
    check(c.preview == nil, "editor: arrow preview cleared")
    drag("LeftButton", 0.6, 0.6, 0.601, 0.6)
    check(#b.items == 2, "editor: tiny drag makes no arrow")

    Editor:SetTool("circle")
    drag("LeftButton", 0.7, 0.5, 0.8, 0.5)
    local circ = b.items[3]
    check(circ and circ.t == "circle" and near(circ.r, 0.1, 1e-6), "editor: circle radius from drag")

    Editor:SetTool("group")
    Editor.group = "R"
    click("LeftButton", 0.4, 0.8)
    check(b.items[4].t == "group" and b.items[4].g == "R", "editor: group dot")

    Editor:SetTool("dot")
    Editor.dotName = nil
    click("LeftButton", 0.2, 0.2)
    check(#b.items == 4, "editor: player tool without a pick opens the picker instead")
    local entries = Editor:RosterEntries()
    check(entries[1].text == "Jake" and entries[#entries].text == "Type a name...", "editor: roster picker lists you")
    entries[1].func()
    click("LeftButton", 0.2, 0.2)
    check(b.items[5].t == "dot" and b.items[5].name == "Jake" and b.items[5].class == "HUNTER", "editor: player dot")

    Editor:SetTool("text")
    Editor.color = 2
    click("LeftButton", 0.5, 0.9)
    local prompt = ns.UI.promptFrame
    check(prompt and prompt:IsShown() and prompt.box:HasFocus(), "editor: text tool opens a prompt")
    prompt.box:SetText("Soak here")
    STUB.Script(prompt.box, "OnEnterPressed")
    local t = b.items[6]
    check(t and t.t == "text" and t.s == "Soak here" and t.c == 2 and near(t.y, 0.9, 1e-9), "editor: text label added")
    check(not prompt:IsShown(), "editor: prompt closes after Enter")

    Editor:SetTool("move")
    drag("LeftButton", 0.25, 0.4, 0.35, 0.45)
    check(near(b.items[1].x, 0.35, 1e-9) and near(b.items[1].y, 0.45, 1e-9), "editor: move drags an item")
    local undoDepth = #Editor.undo
    Editor:Undo()
    check(near(b.items[1].x, 0.25, 1e-9) and #Editor.undo == undoDepth - 1, "editor: undo reverts a move")

    local count = #b.items
    click("RightButton", 0.25, 0.4)
    check(#b.items == count - 1 and b.items[1].t == "arrow", "editor: right-click deletes an item")
    Editor:Undo()
    check(#b.items == count and b.items[1].t == "mark", "editor: undo restores a delete")

    -- right-drag on empty space pans (needs zoom so there is room to pan)
    c:SetView(3, 0.5, 0.5)
    local cx0 = c.cx
    drag("RightButton", 0.5, 0.5, 0.45, 0.5)
    check(c.cx > cx0 and near(b.cx, c.cx, 1e-9), "editor: right-drag pans and saves the view")

    -- arrows moved near the edge keep their shape
    b.items = { { t = "arrow", c = 1, x1 = 0.8, y1 = 0.5, x2 = 0.95, y2 = 0.5 } }
    c:SetView(1, 0.5, 0.5)
    c:SetItems(b.items)
    Editor:SetTool("move")
    drag("LeftButton", 0.85, 0.5, 0.99, 0.5)
    check(near(b.items[1].x2, 1, 1e-9) and near(b.items[1].x2 - b.items[1].x1, 0.15, 1e-9), "editor: arrow stops at the edge without squashing")
end

-- Map, boss, boards -----------------------------------------------------------------------
do
    local b = ns.db.boards[Editor.id]
    Editor:SetMap(2001)
    check(b.map == 2001 and Editor.mapBtn.label:GetText() == "Map: Skyreach Hall", "maps: map button shows the map")
    b.name = "Board 3"
    Editor:FocusBoss("Stormcaller Vael", 0.3, 0.4)
    check(b.name == "Stormcaller Vael" and b.zoom == 2.5, "boss: zooms in and names a default-named board")
    b.name = "My plan"
    Editor:FocusBoss("Stormcaller Vael", 0.3, 0.4)
    check(b.name == "My plan", "boss: never renames a board you named")
    -- the boss menu lists the map's bosses, and copes with a client without the Encounter Journal
    local shown
    local realShow = ns.UI.ShowMenu
    ns.UI.ShowMenu = function(_, e) shown = e end
    Editor:BossMenu()
    check(shown and shown[1].text == "Stormcaller Vael" and not shown[1].disabled, "boss: the menu lists the map's bosses")
    local ej, ejInfo = C_EncounterJournal, EJ_GetEncounterInfo
    C_EncounterJournal, EJ_GetEncounterInfo = nil, nil
    local okMenu = pcall(Editor.BossMenu, Editor)
    check(okMenu and shown[1].disabled, "boss: no Encounter Journal on this client: an empty menu, no error")
    C_EncounterJournal = ej
    Editor:BossMenu()
    check(shown[1].text == "Encounter 3001", "boss: a boss the journal can't name still shows")
    EJ_GetEncounterInfo = ejInfo
    ns.UI.ShowMenu = realShow

    local before = #ns.db.order
    Editor:NewBoard()
    check(#ns.db.order == before + 1 and ns.db.boards[Editor.id].map == 2001, "boards: new board keeps the raid map")
    Editor.nameBox:SetText("Phase 2")
    STUB.Script(Editor.nameBox, "OnTextChanged", true)
    check(ns.db.boards[Editor.id].name == "Phase 2", "boards: typing renames the board")
    Editor:DeleteCurrent()
    check(#ns.db.order == before, "boards: delete removes it")
    while #ns.db.order > 1 do Editor:DeleteCurrent() end
    Editor:DeleteCurrent()
    check(#ns.db.order == 1 and ns.db.boards[ns.db.order[1]].name == "First plan", "boards: deleting the last one leaves a fresh plan")
end

-- Layout: columns and rows line up -------------------------------------------------------
do
    local f = Editor.frame
    local fl, ft, fw = STUB.rect(f)
    local cl, ct, cw, ch = STUB.rect(Editor.canvas.frame)
    check(near((fl + fw) - (cl + cw), 12), "layout: canvas right margin equals the left margin")
    check(near(cl - fl, 12 + 170 + 12), "layout: canvas starts after the left column")
    local nl, nt = STUB.rect(Editor.nameBox)
    check(near(nl - fl, 12), "layout: left column margin")
    local ml, mt = STUB.rect(Editor.mapBtn)
    check(near(ml, cl), "layout: map button aligned with canvas left")
    check(near(ct - ch - mt, 8), "layout: bottom row sits one gap below the canvas")
    local first = STUB.rect(Editor.toolButtons.move)
    local ll, lt, lw = STUB.rect(Editor.toolButtons.text)
    local _, firstTop = STUB.rect(Editor.toolButtons.move)
    check(near(first, cl) and near(ll + lw, cl + cw), "layout: tool row spans exactly the canvas width")
    check(near(firstTop, nt), "layout: tool row lines up with the board name")
    Editor:SetTool("rect")
    local col, colTop, colW = STUB.rect(Editor.options.color)
    local sl = STUB.rect(Editor.options.style)
    check(near(col, cl) and near(sl, col + colW + 16), "layout: colour then style strips on the options row")
    check(near(firstTop - colTop, 26 + 8), "layout: options row one gap under the tools")
    check(near(colTop - ct, 26 + 8), "layout: canvas one gap under the options row")
    Editor:SetTool("group")
    local gl, _, gw = STUB.rect(Editor.options.group)
    check(gl + gw <= cl + cw - 200, "layout: group buttons leave room for the hint")
    Editor:SetTool("move")
end

-- Drawing tools for rooms ----------------------------------------------------------------
do
    local c = Editor.canvas
    local b = ns.db.boards[Editor.id]
    Editor:SetMap(nil)
    b.items = {}
    c:SetItems(b.items)
    local function cursorAt(nx, ny)
        STUB.cursorX = c.map:GetLeft() + nx * c.mw
        STUB.cursorY = c.map:GetTop() - ny * c.mh
    end
    local function stroke(button, path)
        cursorAt(path[1][1], path[1][2])
        STUB.mouseDown[button] = true
        STUB.Script(c.frame, "OnMouseDown", button)
        for i = 2, #path do
            cursorAt(path[i][1], path[i][2])
            STUB.Script(Editor.frame, "OnUpdate")
        end
        STUB.mouseDown[button] = false
        STUB.Script(c.frame, "OnMouseUp", button)
    end

    -- rectangle, style and colour carried through, corners normalised
    Editor:SetTool("rect")
    Editor.color, Editor.style = 7, 2
    stroke("LeftButton", { { 0.6, 0.6 }, { 0.2, 0.3 } })
    local r = b.items[1]
    check(r and r.t == "rect" and r.c == 7 and r.s == 2 and near(r.x1, 0.2, 1e-9) and near(r.y2, 0.6, 1e-9),
        "rect: drawn from any corner")
    stroke("LeftButton", { { 0.5, 0.5 }, { 0.501, 0.7 } })
    check(#b.items == 1, "rect: too thin to keep")
    STUB.shift = true
    stroke("LeftButton", { { 0.7, 0.1 }, { 0.8, 0.13 } })
    STUB.shift = false
    local sq = b.items[2]
    check(near((sq.x2 - sq.x1) * c.mw, (sq.y2 - sq.y1) * c.mh, 1e-6), "rect: shift makes a square on screen")

    -- line: shift straightens, ends snap to existing corners
    Editor:SetTool("line")
    Editor.color = 5
    STUB.shift = true
    stroke("LeftButton", { { 0.1, 0.8 }, { 0.4, 0.81 } })
    STUB.shift = false
    local ln = b.items[3]
    check(ln and ln.t == "line" and ln.y2 == ln.y1, "line: shift locks it horizontal")
    STUB.shift = true
    stroke("LeftButton", { { 0.1, 0.9 }, { 0.2, 0.9 - 0.1 * c.mw / c.mh + 0.004 } })
    STUB.shift = false
    local diag = b.items[4]
    check(near((diag.x2 - diag.x1) * c.mw, (diag.y1 - diag.y2) * c.mh, 1e-6), "line: shift locks it to 45 degrees")
    -- start near the rectangle's corner (0.2, 0.3), end near the line's end
    cursorAt(0.2 + 5 / c.mw, 0.3 + 4 / c.mh)
    STUB.mouseDown.LeftButton = true
    STUB.Script(c.frame, "OnMouseDown", "LeftButton")
    cursorAt(0.4 + 6 / c.mw, 0.8 - 3 / c.mh)
    STUB.Script(Editor.frame, "OnUpdate")
    check(c.snapMark and c.snapMark.x == ln.x2 and c.snapMark.y == ln.y2, "line: snap point is marked while dragging")
    STUB.mouseDown.LeftButton = false
    STUB.Script(c.frame, "OnMouseUp", "LeftButton")
    local wall = b.items[5]
    check(wall.x1 == r.x1 and wall.y1 == r.y1 and wall.x2 == ln.x2 and wall.y2 == ln.y2,
        "line: both ends snap onto existing corners")
    check(c.snapMark == nil, "line: snap mark cleared after drawing")

    -- pen: points collected while dragging, straight runs simplified
    Editor:SetTool("pen")
    local path = {}
    for i = 0, 40 do path[#path + 1] = { 0.1 + i * 0.01, 0.5 } end
    for i = 1, 20 do path[#path + 1] = { 0.5, 0.5 + i * 0.01 } end
    stroke("LeftButton", path)
    local pen = b.items[6]
    check(pen and pen.t == "pen" and #pen.pts == 6, "pen: an L-shaped stroke keeps just its 3 corners")
    check(near(pen.pts[3], 0.5, 1e-9) and near(pen.pts[4], 0.5, 1e-9), "pen: corner point kept exactly")
    local wiggle = {}
    for i = 0, 300 do
        local a = i / 300 * 2 * math.pi * 6
        wiggle[#wiggle + 1] = { 0.5 + 0.3 * math.cos(a / 6) + 0.01 * math.sin(a * 5), 0.5 + 0.3 * math.sin(a / 6) }
    end
    stroke("LeftButton", wiggle)
    local long = b.items[7]
    check(long and #long.pts / 2 <= Codec.MAX_PEN and #long.pts / 2 > 10, "pen: long wiggly stroke capped at the point limit")
    stroke("LeftButton", { { 0.3, 0.3 }, { 0.3005, 0.3 } })
    check(#b.items == 7, "pen: a click without a stroke draws nothing")

    -- all of it survives the wire
    local out = Codec.Decode(Codec.Encode(b))
    check(#out.items == 7, "wire: every room shape decodes")
    check(out.items[1].t == "rect" and out.items[1].s == 2 and out.items[1].c == 7, "wire: rect keeps colour and style")
    check(out.items[3].t == "line" and out.items[3].y1 == out.items[3].y2, "wire: straight line stays straight")
    check(out.items[6].t == "pen" and #out.items[6].pts == 6 and near(out.items[6].pts[3], 0.5, 1 / 4095), "wire: pen points")
    local old = Codec.Decode("KR1;0;100;gAgA;Old;C1gAgAgA")
    check(old.items[1].t == "circle" and old.items[1].s == 1, "wire: circles from 0.1.0 read as zones")
    check(#Codec.Decode("KR1;0;100;gAgA;X;P1gAgAgAgA").items == 1 and #Codec.Decode("KR1;0;100;gAgA;X;P1gAgA").items == 0,
        "wire: pen needs at least two points")
    local copy = Codec.CopyItems(b.items)
    copy[6].pts[1] = 0.99
    check(b.items[6].pts[1] ~= 0.99, "undo: pen points are copied, not shared")

    -- hit testing and moving the new shapes
    check(c:HitTest(0.3, 0.4) == 1, "hit: inside a rectangle")
    check(c:HitTest(0.3, 0.5) == 6, "hit: a pen stroke inside a rectangle wins")
    Editor:SetTool("move")
    stroke("LeftButton", { { 0.45, 0.5 }, { 0.45, 0.45 } })
    check(near(b.items[6].pts[2], 0.45, 1e-9) and near(b.items[6].pts[6], 0.65, 1e-9), "move: pen stroke moves as a whole")
    stroke("LeftButton", { { 0.58, 0.32 }, { 0.38, 0.32 } })
    check(near(b.items[1].x1, 0, 1e-9) and near(b.items[1].x2 - b.items[1].x1, 0.4, 1e-9), "move: rectangle stops at the edge, same size")
    check(c:HitTest(0.95, 0.05) == nil, "hit: empty corner")

    -- style swatches follow the colour
    Editor:SetTool("circle")
    Editor.color = 1
    Editor:RefreshOptions()
    local solid = Editor.styleButtons[2]
    check(solid.icon.__color[1] == ns.COLORS[1][1] and solid.icon.__color[4] == ns.STYLES[2].fill, "styles: swatches preview the colour")
    check(Editor.styleButtons[3].icon.__color[4] == 0, "styles: outline swatch has no fill")
    Editor:SetTool("move")
end

-- Roster builder ------------------------------------------------------------------------
do
    local Roster = ns.Roster
    -- a guild: 4 officers/raiders per class spread, a trial, a social, a level 59
    local classes = { "WARRIOR", "PRIEST", "MAGE", "ROGUE", "HUNTER", "DRUID", "WARLOCK", "PALADIN", "SHAMAN" }
    STUB.guild = {}
    for i = 1, 27 do
        local class = classes[(i - 1) % #classes + 1]
        STUB.guild[i] = { name = ("Raider%02d-Realm"):format(i), rankIndex = (i <= 2) and 1 or 2, level = 60,
            online = i % 3 == 0, class = class }
    end
    table.insert(STUB.guild, { name = "Trialguy-Realm", rankIndex = 3, level = 60, online = true, class = "MAGE" })
    table.insert(STUB.guild, { name = "Socialite-Realm", rankIndex = 4, level = 60, online = false, class = "ROGUE" })
    table.insert(STUB.guild, { name = "Levelling-Realm", rankIndex = 2, level = 59, online = true, class = "HUNTER" })
    table.insert(STUB.guild, { name = "Jake-Realm", rankIndex = 0, level = 60, online = true, class = "HUNTER" })

    SlashCmdList.POGRAID("roster")
    local rosterTab
    for _, t in ipairs(Editor.tabs) do if t.key == "roster" then rosterTab = t end end
    local boardsTab
    for _, t in ipairs(Editor.tabs) do if t.key == "boards" then boardsTab = t end end
    local order = {}
    for i, t in ipairs(Editor.tabs) do order[i] = t.key end
    check(table.concat(order, ",") == "home,profiles,lfg,wishlist,roster,attendance,loot,council,crafting,games,boards,settings",
        "tabs: Home, Profiles ... Crafting, Games, Raid Plans, then Settings")
    do
        -- every gap between tab labels (and before the X) is the same: text
        -- edges from each tab's centre and its label width
        local fl, _, fw = STUB.rect(Editor.frame)
        local edges = {}
        for _, b in ipairs(Editor.topButtons) do
            local l, _, w = STUB.rect(b)
            local tw = b.label:GetStringWidth()
            edges[#edges + 1] = { l + w / 2 - tw / 2, l + w / 2 + tw / 2 }
        end
        local lo, hi = math.huge, -math.huge
        for i = 2, #edges do
            local g = edges[i][1] - edges[i - 1][2]
            lo, hi = math.min(lo, g), math.max(hi, g)
        end
        -- the X is up in the frame's strip: the tabs sit centred in the window
        local mid = (edges[1][1] + edges[#edges][2]) / 2
        check(hi - lo <= 1 and lo >= 20 and math.abs(mid - (fl + fw / 2)) <= 1,
            ("tabs: evenly spaced, centred in the window (gaps %.1f to %.1f)"):format(lo, hi))
        local sel = Editor.tabButtons.roster
        check(near(sel.underline:GetWidth(), sel.label:GetStringWidth() + 16), "tabs: underline is the label plus 8px each side")
    end
    -- the raid tools share one tab, "Raid"; a panel docked to the window's left
    -- edge switches between them
    local labels = {}
    for i, b in ipairs(Editor.topButtons) do labels[i] = b.label:GetText() end
    check(table.concat(labels, ",") == "Home,Profiles,LFG,Wishlist,Raid,Crafting,Games,Settings",
        "tabs: Home, Profiles, LFG, Wishlist, Raid, Crafting, Games, Settings")
    local rt = Editor.tabButtons.roster
    check(rt == Editor.tabButtons.attendance and rt == Editor.tabButtons.loot and rt == Editor.tabButtons.boards
        and rt == Editor.tabButtons.council, "tabs: Roster, Attendance, Loot, Council and Raid Plans share the Raid tab")
    check(rt.bg == nil and rt.edges == nil, "tabs: plain text, no button box")
    check(rt.underline:IsShown() and not Editor.tabButtons.crafting.underline:IsShown(), "tabs: selected tab underlined")
    local sub = Editor.groups.raid.sub
    local subText = {}
    for i, t in ipairs(sub.tabs) do subText[i] = t.label:GetText() end
    check(sub:IsShown() and table.concat(subText, "|") == "Roster|Attendance|Loot|Council|Raid Plans" and sub.tabs[1].selected
        and not sub.tabs[2].selected, "tabs: raid pages have a row of sub-tabs, the open one marked")
    local wl, wt = STUB.rect(Editor.frame)
    local sl, stop, _, sh = STUB.rect(sub)
    local _, ptop = STUB.rect(Editor.tabs[1].page or Editor.frame)
    local rosterPage
    for _, t in ipairs(Editor.tabs) do if t.key == "roster" then rosterPage = t.page end end
    local _, rpt = STUB.rect(rosterPage)
    check(near(wt - stop, 36 + 10) and near(sh, 26) and near((stop - sh) - (rpt - 30), 8),
        "tabs: the sub-tabs sit 10px under the band, 8px above the page's first row")
    do
        -- the classic look: the talent window's tabs, side by side from the page margin
        local fl0 = STUB.rect(Editor.frame)
        local t1, t2 = sub.tabs[1], sub.tabs[2]
        local l1, _, w1, h1 = STUB.rect(t1)
        local l2 = STUB.rect(t2)
        local C = ns.UI.SUBTAB_COLORS
        check(near(l1, fl0 + 12) and near(l2, l1 + w1 + ns.UI.SUBTAB_GAP) and h1 == 26
            and w1 == math.max(ns.UI.SUBTAB_MIN, math.floor(t1.label:GetStringWidth() + 28 + 0.5)),
            "tabs: sub-tabs are the talent window's tabs, side by side from the page margin")
        check(t1.glow:IsShown() and t1.bg.__color[1] == C.selFill[1] and t1.edges[1].__color[1] == C.selEdge[1]
            and t1.label.__textColor[1] == C.selText[1] and not t2.glow:IsShown() and t2.bg.__color[1] == C.fill[1]
            and t2.label.__textColor[1] == C.text[1], "tabs: the open one is warm gold with a bright edge, the others dark")
        STUB.Script(t2, "OnEnter")
        local hoverEdge = t2.edges[1].__color[1]
        STUB.Script(t2, "OnLeave")
        check(hoverEdge == C.hoverEdge[1] and t2.edges[1].__color[1] == C.edge[1], "tabs: hovering a closed tab brightens its edge")
    end
    STUB.Script(sub.tabs[3], "OnClick")
    check(Editor.currentTab == "loot" and rt.label:GetText() == "Raid" and sub.tabs[3].selected and not sub.tabs[1].selected,
        "tabs: a sub-tab switches pages, the Raid tab keeps its name")
    Editor:ShowTab("crafting")
    check(not sub:IsShown(), "tabs: the sub-tabs only show on the raid pages")
    STUB.Script(rt, "OnClick")
    check(Editor.currentTab == "loot" and sub:IsShown() and ns.db.frames.groupTabs.raid == "loot", "tabs: Raid opens the raid page used last")
    ns.db.frames.groupTabs.raid = nil
    Editor:ShowTab("crafting")
    STUB.Script(rt, "OnClick")
    check(Editor.currentTab == "attendance", "tabs: Attendance is the default")
    Editor:ShowTab("roster")
    local lootTab = Editor.tabButtons.crafting
    STUB.Script(lootTab, "OnEnter")
    local hoverText = lootTab.label.__textColor
    STUB.Script(lootTab, "OnLeave")
    local function lum(c) return c[1] + c[2] + c[3] end
    check(hoverText and lum(hoverText) > lum(lootTab.label.__textColor) + 0.2, "tabs: hover brightens a tab")
    local fl0, ft0, fw0, fh0 = STUB.rect(Editor.frame)
    local bl0, bt0, bw0, bh0 = STUB.rect(Editor.band)
    local ul, ut, uw, uh = STUB.rect(rt)
    check(near(bh0, 36) and near(ut - uh, bt0 - bh0), "tabs: sit on the band's bottom edge")
    local pgl, pgt = STUB.rect(rosterTab.page)
    check(near(ft0 - pgt, 16 + ns.SUB_H) and near(fh0, 16 + ns.PAGE_H), "band: raid pages start under their sub-tabs, window grown to fit")
    local _, nameTop = STUB.rect(Roster.nameBox)
    check(near((bt0 - bh0) - nameTop, 10 + ns.SUB_H), "band: a raid page's first row sits under the sub-tab row")
    check(rosterTab.page and rosterTab.page:IsShown() and not boardsTab.page:IsShown(), "tabs: roster tab replaces the boards page")
    check(Editor.tabButtons.roster.selected and not Editor.tabButtons.crafting.selected, "tabs: roster tab button selected")
    local r = Roster:Current()
    check(r and r.size == 20 and r.id and r.rev and r.by == "Jake", "roster: first roster made, with sync fields")

    local pool = Roster:PoolNames()
    check(#pool == 31, "pool: every guild member by default, whatever their level")
    local lvlRow
    Roster.search = "Levelling"
    Roster:RefreshPool()
    Roster.search = nil
    for _, row in ipairs(Roster.poolRows) do if row.player == "Levelling-Realm" then lvlRow = row end end
    check(lvlRow and not lvlRow.name:GetText():find("59", 1, true), "pool: no level after names, even below the cap")
    check(not Roster.poolRows[1].name:GetText():find("60", 1, true), "pool: no level shown at the cap")
    ns.db.guild.maxLevelOnly = true
    pool = Roster:PoolNames()
    local inPool = {}
    for _, n in ipairs(pool) do inPool[n] = true end
    check(#pool == 30 and not inPool["Levelling-Realm"], "pool: max level filter")
    local lvlEntry = Roster:RankEntries()
    check(lvlEntry[#lvlEntry].text == "[x] Max level only (60)", "pool: filter menu names the level")

    -- everyone filtered out: the pool says why
    ns.db.guild.maxLevelOnly = true
    local saveGuild = STUB.guild
    for _, m in ipairs(STUB.guild) do m.level = m.level - 45 end
    Roster:ScanGuild()
    Roster:Refresh()
    check(Roster.poolEmpty:IsShown() and Roster.poolEmpty:GetText():find("Open Ranks", 1, true), "pool: empty pool explains the filters")
    for _, m in ipairs(STUB.guild) do m.level = m.level + 45 end
    Roster:ScanGuild()
    Roster:Refresh()
    check(not Roster.poolEmpty:IsShown(), "pool: message goes away once raiders match")

    -- saves from 0.2.0 had the filter on by default: reset once
    PogRaidDB.version = 1
    PogRaidDB.guild.maxLevelOnly = true
    STUB.Fire("ADDON_LOADED", "PogRaid")
    check(ns.db.guild.maxLevelOnly == false and ns.db.version == 5, "migration: old default filter turned off")
    ns.db.guild.maxLevelOnly = true
    STUB.Fire("ADDON_LOADED", "PogRaid")
    check(ns.db.guild.maxLevelOnly == true, "migration: a filter you turn on stays on")
    Roster:ToggleRank(4, 5)
    pool = Roster:PoolNames()
    inPool = {}
    for _, n in ipairs(pool) do inPool[n] = true end
    check(#pool == 29 and not inPool["Socialite-Realm"], "pool: rank filter drops socials")
    check(Roster:RoleOf(pool[1]) == nil, "pool: nobody has a role until one is set (no class guessing)")
    check(Roster.poolInfo == nil, "pool: no summary line (0.16 dropped it)")

    -- clicking pool rows fills the first open slots
    -- find a pool row the way a player would: type the name in search
    local function rowFor(name)
        Roster.search = name:match("^[^-]+")
        Roster:RefreshPool()
        Roster.search = nil
        for _, row in ipairs(Roster.poolRows) do if row.player == name then return row end end
    end
    local function click(row, button, from)
        Roster:Press(row, button or "LeftButton")
        Roster:Release(row, button or "LeftButton", from or "pool")
    end
    local function drag(row, target, from)
        STUB.cursorX, STUB.cursorY = 100, 100
        Roster:Press(row, "LeftButton")
        STUB.cursorX, STUB.cursorY = 160, 130
        STUB.Script(Roster.page, "OnUpdate")
        STUB.hover = target
        Roster:Release(row, "LeftButton", from)
        STUB.hover = nil
    end
    click(rowFor("Raider01-Realm"))
    click(rowFor("Raider02-Realm"))
    check(r.groups[1][1] == "Raider01-Realm" and r.groups[1][2] == "Raider02-Realm", "roster: click adds to the first open slot")
    check(Roster.slots[1][1].player == "Raider01-Realm" and Roster.groupBoxes[1].count:GetText() == "2/5", "roster: group shows its players")
    check(Roster.slots[1][1].name:GetText() == "Raider01", "roster: names shown without realm")
    check(Roster.slots[1][1].role == nil and Roster.poolRows[1].role == nil, "roster: no role letter on rows")
    check(Roster.poolRows[1].name.__justifyH == "LEFT" and Roster.slots[1][1].name.__justifyH == "LEFT", "roster: names left aligned")
    local pr = Roster.poolRows[1]
    local nl = STUB.rect(pr.name)
    local rl0 = STUB.rect(pr)
    check(near(nl - rl0, 8), "roster: names start 8px in, where the role letter used to be")
    Roster:Add("Raider01-Realm")
    check(r.groups[1][3] == nil, "roster: adding a rostered player does not add them twice")

    -- drag pool player onto an occupied slot: occupant goes back to the pool
    drag(rowFor("Raider03-Realm"), Roster.slots[1][1], "pool")
    check(r.groups[1][1] == "Raider03-Realm" and not Roster:Locate("Raider01-Realm"), "drag: pool onto a slot replaces the occupant")
    -- slot to slot swaps
    Roster:Drop("Raider04-Realm", { kind = "slot", g = 3, s = 5 })
    drag(Roster.slots[1][1], Roster.slots[3][5], "slot")
    check(r.groups[3][5] == "Raider03-Realm" and r.groups[1][1] == "Raider04-Realm", "drag: slot onto slot swaps")
    -- slot to bench, bench to a group box, group to pool
    drag(Roster.slots[1][2], Roster.benchBox, "slot")
    check(r.bench[1] == "Raider02-Realm" and r.groups[1][2] == nil, "drag: slot to bench")
    drag(Roster.benchSlots[1], Roster.groupBoxes[2], "bench")
    check(r.groups[2][1] == "Raider02-Realm" and #r.bench == 0, "drag: bench to a group's first open slot")
    drag(Roster.slots[2][1], Roster.poolPanel, "slot")
    check(not Roster:Locate("Raider02-Realm"), "drag: back to the pool removes")
    -- a short press is a click, not a drag
    STUB.cursorX, STUB.cursorY = 100, 100
    Roster:Press(rowFor("Raider05-Realm"), "LeftButton")
    STUB.cursorX = 103
    STUB.Script(Roster.page, "OnUpdate")
    Roster:Release(rowFor("Raider05-Realm"), "LeftButton", "pool")
    check(Roster:Locate("Raider05-Realm") == "group", "drag: tiny movement still counts as a click")
    -- right-click a slot removes
    local where, g, sl = Roster:Locate("Raider05-Realm")
    click(Roster.slots[g][sl], "RightButton", "slot")
    check(not Roster:Locate("Raider05-Realm"), "roster: right-click removes from the roster")

    -- fill 20 + 2 bench, full group handling
    Roster:Clear()
    for i = 1, 22 do Roster:Add(("Raider%02d-Realm"):format(i)) end
    check(r.groups[4][5] == "Raider20-Realm" and r.bench[2] == "Raider22-Realm", "roster: overflow goes to the bench")
    STUB.printed = {}
    Roster:Drop("Raider21-Realm", { kind = "group", g = 1 })
    check(printedContains("group 1 is full") and r.bench[1] == "Raider21-Realm", "roster: full group refuses a drop")

    -- roles, marks, composition
    Roster:SetRole("Raider01-Realm", "T")
    Roster:SetRole("Raider10-Realm", "T")
    local roles, cls, total = Roster:Composition()
    Roster:SetRole("Raider02-Realm", "H")
    check(total == 20 and roles.T == 2 and roles.H == 0 and roles.M == nil, "composition: only tanks and healers, from marks")
    roles = Roster:Composition()
    check(roles.H == 1, "composition: healer mark counted")
    local _, gT, sT = Roster:Locate("Raider01-Realm")
    local tankSlot = Roster.slots[gT][sT]
    check(tankSlot.roleBar:IsShown() and tankSlot.roleBar.__color[3] == ns.GROUPS.T.color[3], "roles: tank stripe on the row")
    local _, gN, sN = Roster:Locate("Raider03-Realm")
    check(not Roster.slots[gN][sN].roleBar:IsShown(), "roles: no stripe without a role")
    Roster.search = "Raider01"
    Roster:RefreshPool()
    Roster.search = nil
    local pm = Roster:PlayerEntries("Raider01-Realm")
    local labels = {}
    for _, x in ipairs(pm) do labels[#labels + 1] = x.text end
    local joined = table.concat(labels, "|")
    check(joined:find("> Tank", 1, true) and joined:find("   Healer", 1, true) and joined:find("   No role", 1, true)
        and not joined:find("Melee", 1, true), "roles: menu offers Tank, Healer, No role")
    pm[#pm].func()
    check(Roster:RoleOf("Raider01-Realm") == nil, "roles: No role clears it")
    Roster:SetRole("Raider01-Realm", "T")
    STUB.Script(tankSlot, "OnEnter")
    check(GameTooltip.lines[2] == "Tank", "roles: tooltip names the role")
    STUB.Script(tankSlot, "OnLeave")
    Roster:SetRole("Raider25-Realm", "H")
    pool = Roster:PoolNames()
    check(pool[1] == "Raider25-Realm", "roles: a marked healer sorts to the top of the unrostered pool")
    Roster:SetRole("Raider25-Realm", nil)
    check(cls.WARRIOR == 3 and cls.PRIEST == 3 and cls.MAGE == 2, "composition: class counts")
    check(Roster.compRoles.T:GetText() == "Tanks 2" and Roster.compRoles.H:GetText() == "Healers 1"
        and Roster.compRoles.M == nil and Roster.compTotal:GetText() == "20 / 20", "composition: shown")
    Roster:SetMark("Raider07-Realm", "out")
    Roster:SetMark("Raider08-Realm", "tent")
    local _, g7, s7 = Roster:Locate("Raider07-Realm")
    check(Roster.slots[g7][s7].note:GetText() == "out", "marks: shown on the slot")
    pool = Roster:PoolNames()
    check(pool[#pool] == "Raider07-Realm", "marks: players marked out sort to the bottom of the pool")
    local menu = Roster:PlayerEntries("Raider08-Realm")
    local marked
    for _, x in ipairs(menu) do if x.text:find("> ", 1, true) == 1 then marked = marked or x.text end end
    check(marked == "> Tentative", "marks: menu shows the current mark")

    -- size change moves extra groups to the bench
    Roster:SetSize(10)
    check(r.size == 10 and #r.bench == 12 and Roster.groupBoxes[3]:IsShown() == false, "size: 20 to 10 benches groups 3 and 4")
    Roster:SetSize(20)
    check(Roster.groupBoxes[3]:IsShown() and #r.bench == 12, "size: growing leaves the bench alone")
    for i = 11, 20 do Roster:Drop(("Raider%02d-Realm"):format(i), { kind = "group", g = math.floor((i - 11) / 5) + 3 }) end
    check(r.groups[4][5] == "Raider20-Realm" and #r.bench == 2, "size: benched players dragged back")

    -- Discord text
    local text = Roster:DiscordText()
    check(text:find("Group 1: Raider01, Raider02", 1, true) and text:find("Bench: Raider21, Raider22", 1, true)
        and text:find("Tanks 2, Healers 1", 1, true) and not text:find("Melee", 1, true) and not text:find("-Realm", 1, true),
        "discord: groups, bench, roles, short names")

    -- invites: solo invites 4, converts on first join, then the rest
    STUB.invites, STUB.converts = {}, 0
    STUB.party, STUB.roster = nil, nil
    local wasLeader, wasAssist = STUB.isLeader, STUB.isAssist
    STUB.isLeader, STUB.isAssist = true, false -- (whoever invites leads once the first one accepts)
    Roster:Invite()
    check(#STUB.invites == 4 and #Roster.pendingInvites == 15, "invite: 4 now while solo (one marked out is skipped)")
    for _, n in ipairs(STUB.invites) do check(n ~= "Raider07-Realm", "invite: skips players marked out") end
    STUB.party = { { name = "Raider01", class = "WARRIOR" } }
    STUB.Fire("GROUP_ROSTER_UPDATE")
    check(STUB.converts == 1 and #STUB.invites == 4, "invite: converts to raid after the first accept")
    STUB.party = nil
    STUB.roster = { { name = "Jake", rank = 2, class = "HUNTER" }, { name = "Raider01", class = "WARRIOR" } }
    STUB.Fire("GROUP_ROSTER_UPDATE")
    check(#STUB.invites == 19 and Roster.pendingInvites == nil, "invite: the rest go out once in a raid")
    STUB.invites = {}
    Roster:Invite()
    check(#STUB.invites == 18, "invite: again only invites who is missing")
    -- 0.16.2: someone who can't invite is told so, and nothing waits
    STUB.invites, STUB.printed = {}, {}
    STUB.isLeader = false
    Roster:Invite()
    check(#STUB.invites == 0 and printedContains("only the raid leader or an assistant can invite"),
        "invite: a raider who isn't leader or assist is told, nothing sent")
    STUB.roster, STUB.party = nil, { { name = "Raider01", class = "WARRIOR" } }
    STUB.converts = 0
    Roster:Invite()
    check(STUB.converts == 0 and Roster.pendingInvites == nil and printedContains("only the party leader can invite"),
        "invite: in someone else's party, no convert and nothing waiting")
    -- invites waiting for a raid are dropped if nobody accepts for two minutes
    STUB.party, STUB.isLeader = nil, true
    Roster:Invite()
    check(Roster.pendingInvites and #Roster.pendingInvites > 0, "invite: (solo: the rest wait for the raid)")
    STUB.Advance(Roster.PENDING_FOR + 1)
    STUB.invites = {}
    STUB.roster = { { name = "Jake", rank = 2, class = "HUNTER" }, { name = "Raider01", class = "WARRIOR" } }
    STUB.Fire("GROUP_ROSTER_UPDATE")
    check(Roster.pendingInvites == nil and #STUB.invites == 0, "invite: and don't go out hours later in some other raid")
    STUB.isLeader, STUB.isAssist = wasLeader, wasAssist

    -- arrange: build a raid of the 19 invited (+ Jake, not rostered), all in wrong groups
    STUB.roster = { { name = "Jake", rank = 2, class = "HUNTER", sub = 1 } }
    local k = 0
    for g = 1, 4 do
        for s = 1, 5 do
            local n = r.groups[g][s]
            if n and n ~= "Raider07-Realm" then
                k = k + 1
                table.insert(STUB.roster, { name = n:match("^[^-]+"), class = "MAGE", sub = (k % 5) + 4 })
            end
        end
    end
    -- groups 4..8 are over-full on purpose: sub (k%5)+4 puts 4 people each in 4-8
    STUB.isLeader = true
    STUB.printed = {}
    Roster:Arrange()
    local guard = 0
    while Roster.arranging and guard < 200 do
        guard = guard + 1
        STUB.Fire("GROUP_ROSTER_UPDATE")
    end
    local ok = true
    for _, m in ipairs(STUB.roster) do
        local want
        for g = 1, 4 do for s = 1, 5 do
            if r.groups[g][s] and r.groups[g][s]:match("^[^-]+") == m.name then want = g end
        end end
        if want and m.sub ~= want then ok = false end
    end
    check(ok and printedContains("groups arranged"), "arrange: everyone ends up in their planned group")
    check(guard < 60, "arrange: one move per roster update, finishes quickly")
    STUB.isLeader = false
    STUB.printed = {}
    Roster:Arrange()
    check(printedContains("needs leader or assistant"), "arrange: refuses without lead/assist")
    STUB.roster = nil

    -- rosters: duplicate is independent, delete leaves a tombstone
    local copy = Roster:New(r)
    check(copy.id ~= r.id and copy.groups[1][1] == r.groups[1][1] and copy.name:find("(copy)", 1, true), "rosters: duplicate copies groups")
    copy.groups[1][1] = nil
    check(r.groups[1][1] ~= nil, "rosters: duplicate does not share tables")
    local copyId = copy.id
    local del = Roster.deleteBtn
    STUB.Script(del, "OnClick")
    check(not ns.db.guild.rosters[copyId].deleted and del.label:GetText() == "Sure?", "rosters: first Delete click only asks")
    STUB.Advance(3)
    check(del.label:GetText() == "Delete", "rosters: the ask times out back to Delete")
    STUB.Script(del, "OnClick")
    STUB.Script(del, "OnClick")
    check(ns.db.guild.rosters[copyId].deleted and ns.db.guild.rosters[copyId].rev, "rosters: delete keeps a tombstone for sync")
    check(#Roster:List() == 1 and Roster:Current().id == r.id, "rosters: deleted roster hidden, previous selected")
    local entries = Roster:RosterEntries()
    check(entries[1].text == r.name and entries[#entries].text == "Duplicate this roster", "rosters: picker lists rosters and actions")
    local dl, _, dw = STUB.rect(del)
    local nbl, _, nbw = STUB.rect(Roster.nameBox)
    local s10 = STUB.rect(Roster.sizeButtons[10])
    check(near(dl, nbl + nbw + 8) and near(dl + dw + 8, s10), "layout: Delete sits one gap from the name and the sizes")

    -- manual players (pugs)
    local pug = Roster:AddManual("pugwizard", "MAGE")
    check(pug == "Pugwizard" and ns.db.guild.players.Pugwizard.manual, "pool: pugs can be added by name")
    Roster:ScanGuild()
    check(ns.db.guild.players.Pugwizard ~= nil, "pool: a guild rescan keeps pugs")

    -- layout: right column matches the boards grid, rows line up
    local page = rosterTab.page
    local pl, pt = STUB.rect(page)
    local g1l, g1t, g1w = STUB.rect(Roster.groupBoxes[1])
    local g4l, _, g4w = STUB.rect(Roster.groupBoxes[4])
    local bl, bt, bw = STUB.rect(Roster.benchBox)
    local cl2, ct2, cw2, ch2 = STUB.rect(Roster.compBox or Roster.benchBox)
    local pooll, poolt, poolw, poolh = STUB.rect(Roster.poolPanel)
    check(near(g1l - pl, 12 + 262 + 12) and near(g4l + g4w, pl + 902 - 12), "layout: group grid spans the right column")
    check(near(bl, g1l) and near(bl + bw, g4l + g4w), "layout: bench as wide as the group grid")
    local b5l = STUB.rect(Roster.benchSlots[2])
    local s2l = STUB.rect(Roster.slots[2][1])
    check(near(b5l, s2l), "layout: bench columns line up with group columns")
    check(near(pooll - pl, 12) and near(pooll + poolw, pl + 12 + 262), "layout: pool fills the left column")
    local nl, nt = STUB.rect(Roster.nameBox)
    local _, groupTop = STUB.rect(Roster.groupBoxes[1])
    check(near(nt - groupTop, 26 + 8), "layout: groups one gap under the top row")
    local _, poolTop = STUB.rect(Roster.poolPanel)
    check(near(groupTop - poolTop, 26 + 8), "layout: pool list starts one row below the groups' top")
    local L = Roster.layout
    check(near(L.COMP_Y + L.COMP_H, L.LIST_Y + L.LIST_H), "layout: composition box ends level with the pool list")
    check(L.COMP_H >= 80, "layout: composition box has room for two class rows")
    Editor:ShowTab("boards")
    check(boardsTab.page:IsShown() and not rosterTab.page:IsShown(), "tabs: back to boards")
end

-- Attendance ----------------------------------------------------------------------------
do
    local Att = ns.Attendance
    local Roster = ns.Roster
    local r = Roster:Current()
    local G = ns.db.guild
    -- raid of Jake + Raider01..10 (raid roster names have no realm), Raider10 offline
    local function raid(list)
        STUB.roster = { { name = "Jake", rank = 2, class = "HUNTER" } }
        for _, i in ipairs(list) do
            table.insert(STUB.roster, { name = ("Raider%02d"):format(i), class = "MAGE", online = i ~= 10 })
        end
    end
    local all10 = { 1, 2, 3, 4, 5, 6, 7, 8, 9, 10 }
    raid(all10)
    STUB.instance = { "Skyreach Spire", "raid" }
    STUB.isLeader, STUB.isAssist = false, false
    Att:Check()
    check(Att:Active() == nil, "attendance: raiders who don't lead or assist don't record")
    STUB.isLeader = true
    STUB.printed = {}
    Att:Check()
    local s = Att:Active()
    check(s and s.name == "Skyreach Spire" and s.snaps == 1 and printedContains("recording"), "attendance: starts in a raid instance when leading")
    check(s.id and s.rev and s.by == "Jake" and s.rosterId == r.id, "attendance: session has sync fields and links the roster")
    check(s.present["Raider01-Realm"] == 1 and s.present["Raider10-Realm"] == nil, "attendance: raid names map to guild records, offline not counted")
    check(s.present["Jake-Realm"] == 1, "attendance: the recorder counts too")

    -- 5-minute snapshots via the timer; Raider09 leaves after the second
    STUB.Advance(300)
    check(s.snaps == 2, "attendance: snapshot every 5 minutes")
    raid({ 1, 2, 3, 4, 5, 6, 7, 8, 10 })
    STUB.Advance(300)
    STUB.Advance(300)
    check(s.snaps == 4 and s.present["Raider09-Realm"] == 2, "attendance: leaving stops the count")
    check(s.firstAt["Raider01-Realm"] == s.start and s.lastAt["Raider09-Realm"] == s.start + 300,
        "attendance: when each player was first and last seen")
    check(Att:Credit(s, "Raider01-Realm") == 1 and Att:Status(s, "Raider09-Realm") == "present",
        "attendance: no one is early until the night is over")

    -- a boss kill logs and snapshots
    STUB.Fire("ENCOUNTER_END", 3001, "Stormcaller Vael", 14, 20, 1)
    STUB.Fire("ENCOUNTER_END", 3002, "The Gale", 14, 20, 0)
    check(#s.bosses == 2 and s.bosses[1].success and not s.bosses[2].success and s.snaps == 6, "attendance: kills and wipes logged with a snapshot each")

    -- bench credit from the linked roster (Raider21/22 are on its bench)
    check(Att:Status(s, "Raider21-Realm") == "bench" and Att:Credit(s, "Raider21-Realm") == 1, "attendance: bench earns credit")
    G.benchCredit = false
    Att.cache = nil
    check(Att:Credit(s, "Raider21-Realm") == 0, "attendance: bench credit can be turned off")
    G.benchCredit = nil
    -- rostered but never came
    local names = Att:SessionNames(s)
    local seen = {}
    for _, n in ipairs(names) do seen[n] = true end
    check(seen["Raider15-Realm"] and Att:Status(s, "Raider15-Realm") == "absent", "attendance: rostered no-shows listed as absent")
    check(names[1] ~= nil and Att:Credit(s, names[1]) >= Att:Credit(s, names[#names]), "attendance: night sorted by credit")

    -- overrides
    Att:SetOverride(s, "Raider10-Realm", 1)
    check(Att:Credit(s, "Raider10-Realm") == 1 and Att:Status(s, "Raider10-Realm") == "set present", "attendance: override to present")
    local menu = Att:PlayerMenu(s, "Raider10-Realm")
    menu[#menu].func()
    check(Att:Credit(s, "Raider10-Realm") == 0, "attendance: override can be cleared")

    -- leaving the raid ends the night after 10 minutes, at the last snapshot
    local lastSnap = s.lastSnap
    STUB.roster = nil
    STUB.Fire("GROUP_ROSTER_UPDATE")
    STUB.Advance(300)
    check(Att:Active() == s, "attendance: a short break keeps the night open")
    STUB.Advance(330)
    check(Att:Active() == nil and s.stop == lastSnap, "attendance: night ends 10 minutes after leaving")

    -- two more nights for the summary; Raider01 misses one
    STUB.instance = { "Skyreach Spire", "raid" }
    raid({ 2, 3 })
    Att:Check()
    local s2 = Att:Active()
    STUB.Advance(300)
    Att:End()
    raid({ 1, 2 })
    STUB.Advance(60)
    Att:Check()
    local s3 = Att:Active()
    Att:End()
    check(s2 and s3 and s2 ~= s3 and #Att:Sessions() == 3, "attendance: separate nights")
    local sum = Att:Summary()
    local r1, r2 = sum.byName["Raider01-Realm"], sum.byName["Raider02-Realm"]
    check(sum.weeks == 1 and sum.nights == 3 and r1.last8 == 1 and r1.attended == 1,
        "summary: missing one night of the week still counts the week (best night)")
    check(r2.last8 == 1 and r2.all == 1, "summary: perfect attendance")
    check(ns.Sync:Store("nights")[s3.id] and ns.Sync:Store("nights")[s3.id].seen:find("Raider01-Realm:1:0:0", 1, true),
        "sharing: a night we recorded is shared with the officers")
    check(Att:Percent("Raider01-Realm") == r1.last8 and Att:Percent("Nobody") == 0, "summary: percent lookup")

    -- the roster pool shows it
    SlashCmdList.POGRAID("roster")
    Roster.search = "Raider01"
    Roster:RefreshPool()
    Roster.search = nil
    local row
    for _, rw in ipairs(Roster.poolRows) do if rw.player == "Raider01-Realm" then row = rw end end
    check(row and row.att == nil, "roster: no attendance column in the pool")
    STUB.Script(row, "OnEnter")
    check(table.concat(GameTooltip.lines, "|"):find("Attendance, weeks (4 / 8 / all) | 100% / 100% / 100%", 1, true) ~= nil,
        "roster: weekly attendance in the hover tooltip")
    STUB.Script(row, "OnLeave")

    -- tab UI
    SlashCmdList.POGRAID("attendance")
    check(Att.page and Att.page:IsShown(), "attendance: tab opens")
    check(Att.listRows[1].label:GetText() == "Summary" and Att.listRows[2].sessionId == s3.id, "attendance: summary first, newest night next")
    check(Att:Viewing() == s3, "attendance: opens on the night last recorded")
    STUB.Script(Att.listRows[1], "OnClick")
    check(Att.headCells[3].text:GetText():find("Last 8 wks", 1, true) and Att.tableRows[1].player ~= nil
        and Att.info:GetText() == "" and Att.listRows[2].count:GetText() == "", "attendance: summary table, by week, no counts")
    STUB.Script(Att.headCells[1], "OnClick")
    check(Att.sortCol == "name" and Att.tableRows[1].player < Att.tableRows[2].player, "attendance: header click sorts")
    Att.sortCol = nil
    STUB.Script(Att.listRows[4], "OnClick")
    check(Att:Viewing() == s and Att.headCells[2].text:GetText() == "Status", "attendance: clicking a night shows its players")
    check(Att.info:GetText():find("1 kill, 1 wipe", 1, true), "attendance: night info line")
    check(Att.startBtn:IsEnabled() ~= false, "attendance: start enabled when not recording")

    -- export
    local csv = Att:CSV()
    check(csv:find("^Player,Last 4 weeks,Last 8 weeks,All weeks,Weeks attended\n") and csv:find("\nRaider01,100,100,100,1", 1, true),
        "export: CSV")
    check(Att:DiscordText():find("Raider02 100%", 1, true), "export: Discord text")

    -- delete a night (two clicks), tombstone kept
    STUB.Script(Att.deleteBtn, "OnClick")
    STUB.Script(Att.deleteBtn, "OnClick")
    check(G.sessions[s.id].deleted and #Att:Sessions() == 2 and Att:Viewing() == nil, "attendance: delete night leaves a tombstone")
    check(ns.Sync:Store("nights")[s.id] == nil or ns.Sync:Store("nights")[s.id].deleted, "sharing: and the delete is shared")

    -- stale session closed on sight (e.g. logged out mid-raid overnight)
    raid({ 1 })
    Att:Check()
    local s4 = Att:Active()
    STUB.now = STUB.now + 5 * 3600
    Att:Check()
    check(s4.stop ~= nil and Att:Active() ~= s4, "attendance: stale night closed, not continued")
    if Att:Active() then Att:End() end

    -- a benched player who is called in stops earning bench time
    local r2 = Roster:Current()
    table.insert(r2.bench, "Raider05-Realm")
    raid({ 1 })
    Att:Check()
    local sb = Att:Active()
    STUB.Advance(1200) -- called in 20 minutes into the night
    raid({ 1, 5 })
    Att:Snapshot(sb)
    check(sb.benchSnaps["Raider05-Realm"] == 2 and sb.present["Raider05-Realm"] == 1, "attendance: bench time only while not in the raid")
    check(sb.firstAt["Raider05-Realm"] - sb.start >= 1200 and Att:Credit(sb, "Raider05-Realm") == 1
        and Att:Status(sb, "Raider05-Realm") == "present", "attendance: called in from the bench isn't late")
    Att:End()
    table.remove(r2.bench)
    Att:DeleteSession(sb)

    -- windows: ten raid weeks, Raider03 only came in the two oldest
    local saved = {}
    for id, x in pairs(G.sessions) do saved[id] = x end
    wipe(G.sessions)
    local base = 2900 * 604800 + 5 * 86400 + 15 * 3600 + 86400 -- a Wednesday
    local function night(id, start, present, snaps)
        G.sessions[id] = { id = id, name = id, start = start, stop = start + 7200, snaps = snaps or 1,
            present = present, benchSnaps = {}, bosses = {}, overrides = {} }
    end
    for i = 1, 10 do
        local present = { ["Raider02-Realm"] = 1 }
        if i <= 2 then present["Raider03-Realm"] = 1 end
        night("n" .. i, base + i * 604800, present)
    end
    Att:Changed()
    local w = Att:Summary().byName["Raider03-Realm"]
    check(w.last4 == 0 and w.last8 == 0 and math.abs(w.all - 0.2) < 1e-9 and w.attended == 2, "summary: last 4 / last 8 / all weeks")
    G.sessions["n9"].present["Raider03-Realm"] = 1
    Att:Changed()
    w = Att:Summary().byName["Raider03-Realm"]
    check(w.last4 == 0.25 and w.last8 == 0.125, "summary: a recent week counts in both windows")
    -- the other raid team's night that week: raiding either counts, never twice
    night("team2", base + 9 * 604800 + 86400, { ["Raider03-Realm"] = 1, ["Raider04-Realm"] = 1 })
    night("team2b", base + 10 * 604800 + 86400, { ["Raider03-Realm"] = 1, ["Raider04-Realm"] = 1 })
    Att:Changed()
    w = Att:Summary().byName["Raider03-Realm"]
    check(w.last4 == 0.5 and Att:Summary().byName["Raider02-Realm"].last4 == 1 and Att:Summary().weeks == 10,
        "summary: two teams, a week counts once either way")
    -- two officers recorded the same raid: listed once (the fuller one)
    night("dupA", base + 3 * 604800 + 3600, { ["Raider02-Realm"] = 5, ["Raider05-Realm"] = 5 }, 5)
    night("dupB", base + 3 * 604800 + 3900, { ["Raider02-Realm"] = 4, ["Raider05-Realm"] = 4 }, 4)
    night("other", base + 3 * 604800 + 3600, { ["Raider11-Realm"] = 5, ["Raider12-Realm"] = 5 }, 5)
    Att:Changed()
    local listed = {}
    for _, x in ipairs(Att:Sessions()) do listed[x.id] = true end
    check(listed.dupA and not listed.dupB and listed.other, "summary: one raid recorded twice shows once, two raids at once both show")
    wipe(G.sessions)
    for id, x in pairs(saved) do G.sessions[id] = x end
    Att:Changed()

    -- late, left early, said so: a two-hour night
    local function mins(n) for _ = 1, n / 5 do STUB.Advance(300) end end
    ns.Sync:Apply(ns.Sync.collections.notice, { id = "Raider04-Realm:" .. ns.RaidDay(), rev = ns.Now(), by = "Raider04-Realm",
        author = "Raider04-Realm", t = ns.Now(), day = ns.RaidDay(), late = true })
    raid({ 1, 2, 3, 5 })
    Att:Check()
    local sl = Att:Active()
    mins(10)
    raid({ 1, 2, 3, 5, 7 })
    mins(10)
    raid({ 1, 2, 3, 5, 7, 6 })
    mins(10)
    raid({ 1, 2, 3, 5, 7, 6, 4 })
    mins(30)
    raid({ 1, 2, 5, 7, 6, 4 })
    mins(55)
    raid({ 1, 2, 7, 6, 4 })
    mins(5)
    Att:End()
    local function cs(n) return Att:Credit(sl, n), Att:Status(sl, n) end
    local c, st = cs("Raider07-Realm")
    check(c == 1 and st == "present", "late: 15 minutes in still counts as on time")
    c, st = cs("Raider06-Realm")
    check(c == 0.5 and st == "late", "late: later than that is 50%, marked late")
    c, st = cs("Raider04-Realm")
    check(c == 1 and st == "late (said so)", "late: saying so ahead of time is full credit")
    c, st = cs("Raider03-Realm")
    check(c == 0.5 and st == "left early", "late: leaving more than 15 minutes early is 50%")
    c, st = cs("Raider05-Realm")
    check(c == 1 and st == "present", "late: leaving in the last 15 minutes is fine")
    Att:DeleteSession(sl)

    -- 0.16.2: late and early count from when the raid gathered and broke up, not from when the
    -- recorder zoned in or left (here they're in 30 minutes early and stay 40 minutes after)
    raid({ 1 })
    Att:Check()
    local sg = Att:Active()
    mins(30)
    raid({ 1, 2, 3, 4, 5, 6 })
    mins(10)
    raid({ 1, 2, 3, 4, 5, 6, 7 })
    mins(15)
    raid({ 1, 2, 3, 4, 5, 6, 7, 8 })
    mins(80)
    raid({ 1, 2, 3, 4, 5, 6, 7 })
    mins(15)
    raid({ 1 })
    mins(40)
    Att:End()
    local function cg(n) return Att:Credit(sg, n), Att:Status(sg, n) end
    local from, to = Att:Times(sg)
    -- (each change shows at the next 5-minute snapshot: the raid is first seen at +35, gone after +150)
    check(from == sg.start + 35 * 60 and to == sg.start + 150 * 60, "gathered: when half the raid had arrived, and left")
    c, st = cg("Raider02-Realm")
    check(c == 1 and st == "present", "gathered: arriving with the raid is on time, though the recorder zoned in 30 minutes earlier")
    c, st = cg("Raider07-Realm")
    check(c == 1 and st == "present", "gathered: 10 minutes after it gathered is still on time")
    c, st = cg("Raider08-Realm")
    check(c == 0.5 and st == "late", "gathered: 25 minutes after is late (leaving 15 before it broke up is fine)")
    c, st = cg("Raider03-Realm")
    check(c == 1 and st == "present", "gathered: leaving with the raid isn't early, though the recorder stayed 40 minutes")
    Att:DeleteSession(sg)

    -- 0.16.2: the night is shared as it goes (after each boss, every 15 minutes), so a crash or
    -- disconnect doesn't lose it
    local nights = ns.Sync:Store("nights")
    raid({ 1, 2, 3, 4, 5 })
    Att:Check()
    local sv = Att:Active()
    check(nights[sv.id] == nil, "live: nothing shared the moment recording starts")
    STUB.Fire("ENCOUNTER_END", 3001, "Stormcaller Vael", 14, 20, 1)
    check(nights[sv.id] and nights[sv.id].stop == nil and nights[sv.id].bosses:find("Stormcaller Vael", 1, true),
        "live: shared after a boss, still open")
    local rev1 = nights[sv.id].rev
    mins(15)
    check(nights[sv.id].rev > rev1 and nights[sv.id].snaps == sv.snaps, "live: and again every 15 minutes")
    -- the game crashes: everything since the last /reload is gone, but another officer has the night
    local liveRec = {}
    for k, v in pairs(nights[sv.id]) do liveRec[k] = v end
    G.sessions[sv.id], G.activeSession, nights[sv.id] = nil, nil, nil
    Att:Changed()
    check(ns.Sync:Apply(ns.Sync.collections.nights, liveRec), "live: (it comes back from another officer)")
    local back = G.sessions[sv.id]
    check(back and back.live and back.stop == nil and back.lastSnap > back.start and Att:Active() == nil,
        "live: a night still going arrives open, with when it was last seen")
    check(not select(2, Att:LateEarly(back, "Raider05-Realm")), "live: nobody has left early from a night still going")
    STUB.printed = {}
    Att:Check()
    check(Att:Active() == back and printedContains("carrying on recording") and not back.live and #Att:Sessions() >= 1,
        "live: back in the raid, the recorder carries on with that night instead of starting another")
    local snapsBefore = back.snaps
    mins(5)
    check(back.snaps == snapsBefore + 1, "live: and keeps snapshotting it")
    Att:End()
    check(back.stop and nights[sv.id].stop == back.stop, "live: ending it shares the finished night")
    Att:DeleteSession(back)

    -- one error mustn't stop recording for the rest of the night
    local realCheck, calls = Att.Check, 0
    Att.Check = function() calls = calls + 1 error("boom") end
    pcall(STUB.Advance, Att.CHECK_EVERY + 1)
    pcall(STUB.Advance, Att.CHECK_EVERY + 1)
    Att.Check = realCheck
    check(calls >= 2, "attendance: an error in one check doesn't stop the next")

    -- "I'll be late / leave early": one click, shared, and the leaders hear it
    STUB.printed = {}
    Att:NoticeMenu()[2].func()
    local nl, ne = Att:MyNotice()
    check(nl and not ne and ns.Sync:Store("notice")["Jake-Realm:" .. ns.RaidDay()].late and printedContains("noted: you'll be late tonight"),
        "notice: I'll be late, shared")
    SlashCmdList.POGRAID("early")
    nl, ne = Att:MyNotice()
    check(nl and ne, "notice: /pog early adds leaving early")
    SlashCmdList.POGRAID("ontime")
    nl, ne = Att:MyNotice()
    check(not nl and not ne and ns.Sync:Store("notice")["Jake-Realm:" .. ns.RaidDay()].deleted, "notice: /pog ontime clears it")
    STUB.printed = {}
    local today = ns.RaidDay()
    local nrec = { id = "Raider08-Realm:" .. today, rev = ns.Now(), by = "Raider08-Realm", author = "Raider08-Realm",
        t = ns.Now(), day = today, early = true }
    ns.Sync:Apply(ns.Sync.collections.notice, nrec)
    check(printedContains("Raider08 will leave early tonight"), "notice: raid leaders hear about it")
    STUB.printed = {}
    Att:OnNotice(nrec)
    check(not printedContains("Raider08"), "notice: once")
    check(not ns.Sync:Apply(ns.Sync.collections.notice, { id = "Raider09-Realm:" .. today, rev = ns.Now(), by = "Raider08-Realm",
        author = "Raider09-Realm", t = ns.Now(), day = today, late = true }), "notice: nobody posts one for someone else")

    -- nights recorded before sharing existed stay on this computer
    G.sessions["old-local"] = { id = "old-local", name = "Old night", start = ns.Now() - 90000, stop = ns.Now() - 86400,
        snaps = 2, present = { ["Raider02-Realm"] = 2 }, benchSnaps = {}, bosses = {}, overrides = {} }
    Att:SetOverride(G.sessions["old-local"], "Raider03-Realm", 1)
    check(ns.Sync:Store("nights")["old-local"] == nil, "sharing: nights from before sharing aren't shared")
    G.sessions["old-local"] = nil
    Att:Changed()

    -- shared nights from another officer arrive; members can't share nights
    local nightRec = { id = "officer-night", rev = ns.Now(), by = "Raider01-Realm", author = "Raider01-Realm", t = ns.Now() - 7200,
        name = "Team two", start = ns.Now() - 7200, stop = ns.Now(), snaps = 24,
        seen = "Raider11-Realm:24:0:7200/Raider12-Realm:10:2400:7200", bench = "Raider13-Realm:24", over = "Raider14-Realm:0.5",
        bosses = "Stormcaller Vael:1:1500" }
    check(ns.Sync:Apply(ns.Sync.collections.nights, nightRec), "sharing: an officer's night arrives")
    local on = G.sessions["officer-night"]
    check(on and on.name == "Team two" and on.present["Raider11-Realm"] == 24 and Att:Credit(on, "Raider11-Realm") == 1
        and Att:Status(on, "Raider12-Realm") == "late" and Att:Credit(on, "Raider13-Realm") == 1
        and Att:Credit(on, "Raider14-Realm") == 0.5 and on.bosses[1].success and on.bosses[1].name == "Stormcaller Vael",
        "sharing: with who came when, the bench, overrides and bosses")
    local forged = {}
    for k, v in pairs(nightRec) do forged[k] = v end
    forged.id, forged.by, forged.author = "member-night", "Raider05-Realm", "Raider05-Realm"
    check(not ns.Sync:Apply(ns.Sync.collections.nights, forged), "sharing: members can't share nights")
    ns.Sync:Apply(ns.Sync.collections.nights, { id = "officer-night", rev = ns.Now() + 1, by = "Raider01-Realm",
        author = "Raider01-Realm", t = nightRec.t, start = nightRec.start, snaps = 0, deleted = true })
    check(G.sessions["officer-night"].deleted, "sharing: an officer's delete reaches us")
    Att:Changed()

    -- layout: same grid as the roster tab
    local page = Att.page
    local pl, pt = STUB.rect(page)
    local tl, tt, tw, th = STUB.rect(Att.table)
    local ll, lt, lw, lh = STUB.rect(Att.listRows[1]:GetParent() or Att.table)
    check(near(tl - pl, 12 + 262 + 12) and near(tl + tw, pl + 902 - 12), "layout: table fills the right column")
    check(near(pt - tt, 98) and near(th, 464), "layout: table on the list rows of the grid")
    local nl2, nt2, nw2, nh2 = STUB.rect(Att.noticeBtn)
    check(near(nl2 + nw2, pl + 12 + 262) and near(pt - nt2, 30 + 26 + 8) and near(nh2, 26),
        "layout: Late / early lines up with the left column, on row 2")
    STUB.roster = nil
    STUB.isLeader = false
    STUB.instance = { "Stormwind", "none" }
    Editor:ShowTab("boards")
end

-- Loot log ------------------------------------------------------------------------------
do
    local Loot, Att, Roster = ns.Loot, ns.Attendance, ns.Roster
    local G = ns.db.guild
    local sword = STUB.Link(19019, "Thunderfury")
    local ring = STUB.Link(17063, "Band of Accuria")
    local blue = STUB.Link(18000, "Rare Belt", "0070dd")
    local green = STUB.Link(18001, "Green Boots", "1eff00")

    -- nothing is logged outside a recording night
    STUB.Fire("CHAT_MSG_LOOT", "Raider01 receives loot: " .. sword .. ".")
    check(#Loot:Entries() == 0, "loot: not logged when attendance isn't recording")

    STUB.roster = { { name = "Jake", rank = 2, class = "HUNTER" }, { name = "Raider01", class = "WARRIOR" },
        { name = "Raider02", class = "PRIEST" } }
    STUB.instance = { "Skyreach Spire", "raid" }
    STUB.isLeader = true
    Att:Check()
    local s = Att:Active()
    check(s ~= nil, "loot: night recording for the loot tests")

    -- chat messages, localized formats
    STUB.Fire("ENCOUNTER_END", 3001, "Stormcaller Vael", 14, 20, 1)
    STUB.Fire("CHAT_MSG_LOOT", "Raider01 receives loot: " .. sword .. ".")
    local e = Loot:Entries()[1]
    check(e and e.player == "Raider01-Realm" and e.itemID == 19019 and e.boss == "Stormcaller Vael" and e.sessionId == s.id,
        "loot: chat loot logged with player, item, boss and night")
    check(e.tag == "ms" and e.quality == 4 and e.id and e.rev and e.by == "Jake", "loot: epic, main spec by default, sync fields")
    STUB.Fire("CHAT_MSG_LOOT", "You receive loot: " .. ring .. ".")
    check(Loot:Entries()[1].player == "Jake-Realm" and Loot:Entries()[1].itemID == 17063, "loot: your own loot")
    STUB.Fire("CHAT_MSG_LOOT", "Raider02 receives loot: " .. blue .. "x2.")
    check(Loot:Entries()[1].link == blue and Loot:Entries()[1].player == "Raider02-Realm", "loot: stacked item message keeps a clean link")
    STUB.Fire("CHAT_MSG_LOOT", "Raider02 receives loot: " .. green .. ".")
    check(#Loot:Entries() == 3, "loot: below Rare skipped by default")
    local seenBeforeQuest = #G.seenLoot
    STUB.Fire("CHAT_MSG_LOOT", "You receive item: " .. STUB.Link(18000, "Quest Reward Blue", "0070dd") .. ".")
    STUB.Fire("CHAT_MSG_LOOT", "You receive item: " .. STUB.Link(18001, "Bought Blue", "0070dd") .. "x2.")
    check(#Loot:Entries() == 3 and #G.seenLoot == seenBeforeQuest,
        "loot: quest rewards and vendor buys ('You receive item') aren't raid loot or a drop")
    -- pugs in the raid (added to the pool by the attendance snapshot) are not guild members
    G.players["Pugsley"] = { manual = true, class = "ROGUE" }
    check(G.scanned and G.players["Raider01-Realm"].inGuild, "loot: (guild roster read for these)")
    STUB.Fire("CHAT_MSG_LOOT", "Pugsley receives loot: " .. STUB.Link(18002, "Pug Epic") .. ".")
    STUB.Fire("ENCOUNTER_LOOT_RECEIVED", 3001, 18003, STUB.Link(18003, "Pug Blade"), 1, "Strangerdanger", "MAGE")
    check(#Loot:Entries() == 3, "loot: loot for players outside the guild is not logged")
    check(Loot:AddManual("Pugsley", STUB.Link(18004, "Pug Ring")) ~= nil, "loot: Add loot still takes a pug")
    Loot:Delete(Loot:Entries()[1])
    G.players["Pugsley"] = nil
    STUB.Fire("CHAT_MSG_LOOT", { __secret = true })
    check(#Loot:Entries() == 3, "loot: hidden (secret) messages ignored safely")

    -- the same drop reported twice (chat + boss loot event) is one entry
    STUB.Fire("ENCOUNTER_LOOT_RECEIVED", 3001, 19019, sword, 1, "Raider01", "WARRIOR")
    check(#Loot:Entries() == 3, "loot: duplicate from a second source merged")
    STUB.Advance(200)
    STUB.Fire("ENCOUNTER_LOOT_RECEIVED", 3001, 19019, sword, 1, "Raider01", "WARRIOR")
    check(#Loot:Entries() == 4 and Loot:Entries()[1].boss == "Stormcaller Vael", "loot: a second copy later is its own entry, boss from the event")
    -- loot roll history
    C_LootHistory = {
        GetSortedInfoForDrop = function(enc, id) return { itemHyperlink = STUB.Link(19100, "Tier Helm"), winner = { playerName = "Raider02" } } end,
        GetInfoForEncounter = function(enc) return { encounterName = "The Gale" } end,
    }
    STUB.Fire("LOOT_HISTORY_UPDATE_DROP", 3002, 1)
    check(Loot:Entries()[1].itemID == 19100 and Loot:Entries()[1].boss == "The Gale", "loot: roll winners from loot history")
    C_LootHistory = nil
    -- boss credit only for loot soon after a kill
    STUB.Advance(700)
    STUB.Fire("CHAT_MSG_LOOT", "Raider02 receives loot: " .. STUB.Link(19200, "Late Cloak") .. ".")
    check(Loot:Entries()[1].boss == nil, "loot: no boss credited long after the kill")

    -- options: quality threshold
    G.lootMinQuality = 2
    STUB.Fire("CHAT_MSG_LOOT", "Raider02 receives loot: " .. green .. ".")
    check(Loot:Entries()[1].itemID == 18001, "loot: threshold lowered to Uncommon")
    local menu = Loot:OptionsMenu()
    check(menu[2].text == "> Uncommon quality", "loot: options show the threshold")
    menu[3].func()
    check(G.lootMinQuality == 3, "loot: threshold back to Rare")

    -- tagging, reassigning, deleting
    local helm
    for _, x in ipairs(Loot:Entries()) do if x.itemID == 19100 then helm = x end end
    local m = Loot:EntryMenu(helm)
    m[3].func()
    check(helm.tag == "os", "loot: tag as off spec")
    Loot:Reassign(helm, "Raider03")
    check(helm.player == "Raider03-Realm", "loot: given to someone else, mapped to the guild record")
    local green1 = Loot:Entries()[1]
    Loot:Delete(green1)
    check(G.loot[green1.id].deleted and #Loot:Entries() == 6, "loot: delete leaves a tombstone")

    -- counts over the last 8 nights feed the roster tooltip
    local c = Loot:Counts()
    check(c["Raider01-Realm"].ms == 2 and c["Raider01-Realm"].total == 2, "counts: main spec items")
    check(c["Raider03-Realm"].ms == 0 and c["Raider03-Realm"].total == 1, "counts: off spec not counted as main spec")
    SlashCmdList.POGRAID("roster")
    local slotName
    local r = Roster:Current()
    local _, g1, s1 = Roster:Locate("Raider01-Realm")
    local slot = Roster.slots[g1][s1]
    STUB.Script(slot, "OnEnter")
    local tip = table.concat(GameTooltip.lines, "\n")
    check(GameTooltip.shown and tip:find("Raider01", 1, true) and tip:find("Loot, last 8 nights | 2 main spec, 2 total", 1, true),
        "roster: hovering a raider shows loot")
    check(tip:find("Attendance, weeks (4 / 8 / all)", 1, true) and tip:find("Officer, level 60", 1, true), "roster: tooltip has rank and attendance")
    STUB.Script(slot, "OnLeave")
    check(not GameTooltip.shown, "roster: tooltip hides")

    -- manual entry: shift-click into the prompt, then the name
    SlashCmdList.POGRAID("loot")
    check(Loot.page and Loot.page:IsShown(), "loot: tab opens")
    Loot:PromptAdd()
    local prompt = ns.UI.promptFrame
    ChatEdit_InsertLink(STUB.Link(19300, "Manual Mace"))
    check(prompt.box:GetText():find("Manual Mace", 1, true), "manual: shift-click puts the link in the prompt")
    STUB.Script(prompt.box, "OnEnterPressed")
    STUB.Advance(0)
    prompt.box:SetText("Raider04")
    STUB.Script(prompt.box, "OnEnterPressed")
    local man = Loot:Entries()[1]
    check(man.itemID == 19300 and man.player == "Raider04-Realm" and man.source == "manual" and man.sessionId == s.id,
        "manual: added to the current night")
    Loot:PromptAdd()
    prompt.box:SetText("not a link")
    STUB.printed = {}
    STUB.Script(prompt.box, "OnEnterPressed")
    check(printedContains("shift-click the item"), "manual: plain text refused")

    -- filters and table
    Loot.player = "Raider01-Realm"
    Loot:Refresh()
    check(#Loot:Filtered() == 2 and Loot.rows[1].entry.player == "Raider01-Realm", "filter: by player")
    check(Loot.playerRows[1].label:GetText() == "All players" and Loot.playerRows[1].count == nil and Loot.info == nil,
        "filter: player list keeps all players, no counts")
    Loot.player = nil
    Loot.searchBox:SetText("tier")
    STUB.Script(Loot.searchBox, "OnTextChanged")
    check(#Loot:Filtered() == 1 and Loot:Filtered()[1].itemID == 19100, "filter: search by item name")
    Loot.searchBox:SetText("")
    STUB.Script(Loot.searchBox, "OnTextChanged")
    Att:End()
    STUB.Advance(60)
    Att:Start()
    STUB.Fire("CHAT_MSG_LOOT", "Raider02 receives loot: " .. STUB.Link(19400, "Next Week Wand") .. ".")
    Att:End()
    local nights = Loot:NightMenu()
    check(nights[1].text == "All nights" and #nights >= 3, "filter: night menu")
    for i = 2, #nights do
        nights[i].func()
        if Loot.night == s.id then break end
    end
    check(Loot.night == s.id and #Loot:Filtered() == 7, "filter: one night")
    check(Loot.rows[1].cells.item:GetText() == Loot:Filtered()[1].link and Loot.rows[1].cells.tag:GetText() ~= "", "table: item link and tag")
    STUB.Script(Loot.rows[1], "OnEnter")
    check(GameTooltip.link == Loot.rows[1].entry.link, "table: hovering shows the item tooltip")

    -- export
    local csv = Loot:CSV()
    check(csv:find("^Date,Player,Item,Item ID,Boss,Tag,Night\n") and csv:find(",Raider01,Thunderfury,19019,Stormcaller Vael,MS,", 1, true),
        "export: CSV")
    check(Loot:DiscordText():find("Raider01: Thunderfury (MS), Stormcaller Vael", 1, true), "export: Discord text")
    Loot.night = nil

    -- layout matches the other tabs
    local pl, pt = STUB.rect(Loot.page)
    local tl, tt, tw, th = STUB.rect(Loot.table)
    check(near(tl - pl, 286) and near(tl + tw, pl + 890) and near(pt - tt, 98) and near(th, 464), "layout: loot table on the grid")
    local ol, ot, ow = STUB.rect(Loot.nightBtn)
    check(near(ol, tl), "layout: night filter aligned with the table")
    STUB.roster = nil
    STUB.isLeader = false
    STUB.instance = { "Stormwind", "none" }
    Editor:ShowTab("boards")
end

-- Home dashboard --------------------------------------------------------------------------
do
    local Home, Roster = ns.Home, ns.Roster
    local G = ns.db.guild

    -- /pog always lands on Home; again on Home closes; from another tab it switches back
    SlashCmdList.POGRAID("loot")
    SlashCmdList.POGRAID("")
    check(Editor.frame:IsShown() and Editor.currentTab == "home", "home: /pog switches to Home from another tab")
    SlashCmdList.POGRAID("")
    check(not Editor.frame:IsShown(), "home: /pog on Home closes the window")
    SlashCmdList.POGRAID("")
    check(Editor.frame:IsShown() and Home.page:IsShown(), "home: /pog opens Home")

    -- guild activity from roster scans
    local before = #G.feed
    STUB.guild[4].level = 60
    local lv = STUB.guild[5]
    lv.level = 42
    G.players[lv.name].level = 40
    table.insert(STUB.guild, { name = "Newbie-Realm", rankIndex = 3, level = 5, online = true, class = "MAGE", zone = "Elwynn Forest" })
    local gone = table.remove(STUB.guild, 6)
    Roster:ScanGuild()
    local kinds = {}
    for i = 1, #G.feed - before do kinds[G.feed[i].kind .. ":" .. G.feed[i].name] = G.feed[i].value or true end
    check(kinds["level:" .. lv.name] == 42, "home: level-up noticed")
    check(kinds["join:Newbie-Realm"] == true, "home: new member noticed")
    check(kinds["leave:" .. gone.name] == true and G.players[gone.name].inGuild == false, "home: member who left noticed")
    check(Home:FeedText(G.feed[1]):find("the guild", 1, true) or Home:FeedText(G.feed[1]):find("reached level", 1, true),
        "home: feed lines read as sentences")
    local lvEntry
    for _, e in ipairs(G.feed) do
        if e.kind == "level" and e.name == lv.name then lvEntry = e break end
    end
    check(Home:FeedText(lvEntry):find("reached level 42", 1, true) and Home:FeedText(lvEntry):find("Raider05", 1, true),
        "home: level-up text")

    -- a roster that has not loaded yet, or hides offline members, must not look like everyone left
    local n = #G.feed
    local saved = STUB.guild
    STUB.guild = {}
    Roster:ScanGuild()
    check(#G.feed == n, "home: empty roster during load is ignored")
    STUB.guild = saved
    STUB.showOffline = false
    local offline = {}
    for i = #STUB.guild, 1, -1 do
        if not STUB.guild[i].online then offline[#offline + 1] = table.remove(STUB.guild, i) end
    end
    Roster:ScanGuild()
    check(#G.feed == n and G.players[offline[1].name].inGuild == true, "home: hidden offline members are not 'left'")
    for _, m in ipairs(offline) do table.insert(STUB.guild, m) end
    STUB.showOffline = true
    Roster:ScanGuild()
    check(#G.feed == n, "home: showing offline again changes nothing")
    table.insert(STUB.guild, gone)
    Roster:ScanGuild()
    check(G.feed[1].kind == "join" and G.feed[1].name == gone.name and G.players[gone.name].inGuild, "home: a member who comes back shows as joining")

    -- guild chat
    STUB.Fire("CHAT_MSG_GUILD", "anyone for Skyreach tonight?", "Raider01-Realm")
    STUB.Fire("CHAT_MSG_GUILD", { __secret = true }, "Raider02-Realm")
    check(G.chat[1].text == "anyone for Skyreach tonight?" and G.chat[1].name == "Raider01-Realm", "home: guild chat kept")
    check(G.chat[2] == nil or G.chat[2].text ~= nil, "home: hidden chat skipped")
    for i = 1, 120 do STUB.Fire("CHAT_MSG_GUILD", "spam " .. i, "Raider02-Realm") end
    check(#G.chat == Home.CHAT_MAX and G.chat[1].text == "spam 120", "home: chat capped, newest first")

    -- header: like the game's guild window
    STUB.motd = "Raid Thursday 8pm, bring flasks"
    STUB.guildInfo = "Loot: council. Attendance 75% for priority."
    STUB.canEditMOTD = false
    Home:Refresh()
    local hd = Home.header
    -- a real message starts with a "MOTD: " label in the title colour (0.16)
    local function motd() return ((hd.motd:GetText() or ""):gsub("^|c%x%x%x%x%x%x%x%x" .. Home.MOTD_LABEL .. "|r", "")) end
    check(hd.name:GetText() == "<Pog Squad>" and motd() == STUB.motd, "header: guild name in angle brackets, and the MOTD")
    -- a change arrives with GUILD_MOTD, even while the game still answers with the old one
    STUB.Fire("GUILD_MOTD", "New message, raid moved to Friday")
    check(motd() == "New message, raid moved to Friday", "header: a new message of the day shows at once")
    -- a blank one (the game sends one at login before the message is in) doesn't hide the real one
    STUB.Fire("GUILD_MOTD", "")
    check(motd() == STUB.motd, "header: a blank GUILD_MOTD keeps the game's message")
    local realMotd = STUB.motd
    STUB.motd = ""
    STUB.Fire("GUILD_MOTD", "")
    check(hd.motd:GetText() == "No message of the day.", "header: a cleared message clears")
    STUB.motd = realMotd
    Home.heardMOTD = nil
    Home:Refresh()
    check(hd.name.__fontSize == 22 and hd.motd.__fontSize == 12 and hd.name.__textColor[1] == 1 and hd.name.__textColor[2] == 0.82,
        "header: the guild's name big and gold")
    check(hd.logo == nil and hd.plate == nil, "header: no logo (it's in the window's corner)")
    check(hd.parchment ~= nil and hd.inset == nil and Home.feedCard.inset == nil,
        "header: faint parchment on Home's cards, no inset edges")
    -- the background: a mid grey with the marble over it, a shade lighter than the cards
    local wf = ns.Editor.frame
    check(wf.stone.__texture == ns.UI.SURFACE and ns.UI.SURFACE == ns.UI.Theme("night").surface and wf.stone.__blend == "ADD" and wf.bg.__color[1] == ns.UI.BACKING[1]
        and ns.UI.BACKING[1] > ns.UI.CARD[1], "home: the window is textured grey, a shade lighter than the cards (gentle breaks)")
    -- cards: lighter grey stone, lit from above, no borders
    local fc = Home.feedCard
    check(fc.marble and fc.marble.__texture == ns.UI.SURFACE and fc.marble.__blend == "ADD"
        and fc.bg.__color[1] == ns.UI.CARD[1]
        and fc.shade.__gradient and fc.shade.__gradient[1] == "VERTICAL" and fc.shade.__gradient[2].a == 0.30
        and fc.shade.__gradient[3].a == 0.06 and #fc.edges == 0, "home: cards are textured stone, lit from above")
    check(fc.softEdge and fc.softEdge.__backdrop.edgeFile == ns.UI.FILES.tooltip and fc.softEdge.__backdrop.edgeSize == 12
        and fc.softEdge.__borderColor[1] == ns.UI.CARD_EDGE[1] and fc.softEdge.__borderColor[4] == ns.UI.CARD_EDGE[4],
        "home: cards have the game's soft edge, toned down")
    local board = CreateFrame("Frame")
    ns.UI.Card(board, { 0.03, 0.03, 0.035, 1 })
    check(board.marble == nil and board.shade == nil, "home: a card with its own colour (game boards) stays flat")
    check(Home.StatValues == nil and hd.counts == nil, "header: no member counts (0.16)")
    check(hd.tiles == nil and Home.chart == nil and hd.edit == nil and hd.stats == nil,
        "header: no stat tiles, no level chart, no MOTD edit button")
    -- the guild's own card: name, the message (two lines), counts under it; no countdown
    check(hd.launch == nil and Home.Countdown == nil, "header: no launch countdown")
    -- 0.16: the name and message centred on a short card; no banner, no counts, no level spread
    local hl0, ht0, hw0, hh0 = STUB.rect(hd)
    local nl, nt, nameW = STUB.rect(hd.name)
    local ml, mt0, mw0 = STUB.rect(hd.motd)
    check(hh0 == Home.layout.HEADER_H and hw0 == Home.layout.LEFT_W and mt0 < nt and near(ml + mw0 / 2, nl + nameW / 2),
        "header: a short card as wide as Activity, the name centred over the message")
    check(hd.banner == nil and Home.LevelSpread == nil, "header: no guild banner, no level spread")

    -- achievements in the activity feed
    local ach = "|cffffff00|Hachievement:6:Jake:1:9:25:26:0:0:0:0|h[Level 10]|h|r"
    STUB.Fire("CHAT_MSG_GUILD_ACHIEVEMENT", "%s has earned the achievement " .. ach .. "!", "Raider01-Realm")
    check(G.feed[1].kind == "ach" and G.feed[1].value == ach and G.feed[1].name == "Raider01-Realm", "feed: achievement logged with its link")
    check(Home:FeedText(G.feed[1]):find("earned", 1, true) and Home:FeedText(G.feed[1]):find("[Level 10]", 1, true), "feed: achievement text")
    STUB.Fire("CHAT_MSG_GUILD_ACHIEVEMENT", "no link here", "Raider01-Realm")
    check(G.feed[1].value == ach, "feed: messages without an achievement ignored")
    Home:Refresh()
    STUB.Script(Home.feedCard.rows[1], "OnEnter")
    check(GameTooltip.link == ach, "feed: hovering an achievement shows it")

    -- message board: Jake is guild master here, so an officer
    local Social = ns.Social
    STUB.sent = {}
    check(Social:CanPost(), "board: officers can post")
    local bc = Home.boardCard
    check(bc.newPost:IsShown() and bc.empty:IsShown(), "board: empty board offers New post")
    STUB.Script(bc.newPost, "OnClick")
    local comp = ns.UI.composeFrame
    check(comp:IsShown() and comp.field1:IsShown(), "board: compose opens with a title field")
    comp.field1:SetText("Raid Thursday")
    comp.field2:SetText("Skyreach Spire at 8. Flasks and food.")
    STUB.Script(comp.submit, "OnClick")
    check(#Social:Posts() == 1 and Social:Posts()[1].title == "Raid Thursday" and not comp:IsShown(), "board: post created")
    check(#STUB.sent >= 1 and STUB.sent[1].channel == "GUILD" and STUB.sent[1].text:sub(1, 1) == "Y", "board: post shared with the guild")
    Home:Refresh()
    check(bc.posts[1]:IsShown() and bc.posts[1].title:GetText() == "Raid Thursday"
        and not bc.posts[1].meta:GetText():find("comment", 1, true), "board: post listed, no comment count")
    local realCover, covers = ns.Art.Cover, {}
    ns.Art.Cover = function(f, item, w, h)
        if f == bc then covers[#covers + 1] = h end
        return realCover(f, item, w, h)
    end
    STUB.Script(bc.posts[1], "OnClick")
    check(Home.openPost ~= nil and bc.thread:IsShown() and bc.back:IsShown() and not bc.newPost:IsShown(), "board: clicking a post opens the thread")
    check(bc:GetHeight() == Home.layout.BODY_H and not Home.chatCard:IsShown() and not Home.chatsCard:IsShown()
        and covers[#covers] == Home.layout.BODY_H and bc.thread.visible >= 3,
        "board: an open post takes the whole column, over guild chat, the art refitted")
    check(bc.thread.body:GetText():find("Flasks and food", 1, true), "board: thread shows the full message")
    STUB.Script(bc.thread.add, "OnClick")
    check(comp:IsShown() and not comp.field1:IsShown(), "board: comment compose has no title")
    comp.field2:SetText("Count me in")
    STUB.Script(comp.field2, "OnEnterPressed")
    check(bc.thread.comments[1]:IsShown() and bc.thread.comments[1].text:GetText() == "Count me in"
        and bc.thread.count:GetText() == "Comments", "board: comment shows in the thread")
    STUB.Script(bc.thread.comments[1], "OnClick") -- right-click menu on your own comment opens without errors
    STUB.Script(bc.pinBtn, "OnClick")
    check(Social:Posts()[1].pinned == true and bc.pinBtn.label:GetText() == "Unpin", "board: pin from the thread")
    local cm = Social:Comments(Social:Posts()[1].id)[1]
    Social:Remove("comments", cm)
    Home:Refresh()
    check(#Social:Comments(Social:Posts()[1].id) == 0 and bc.thread.count:GetText() == "No comments yet", "board: comment deleted")
    STUB.Script(bc.back, "OnClick")
    check(Home.openPost == nil and bc.posts[1].pin:GetText() == "Pinned", "board: back to the list, pinned marked")
    check(bc:GetHeight() == Home.layout.BOARD_H and Home.chatCard:IsShown() and Home.chatsCard:IsShown()
        and covers[#covers] == Home.layout.BOARD_H, "board: back, Chats and guild chat return, the art fits again")
    ns.Art.Cover = realCover
    STUB.Script(bc.posts[1], "OnClick")
    STUB.Script(bc.delete, "OnClick")
    check(#Social:Posts() == 1, "board: first Delete click only asks")
    STUB.Script(bc.delete, "OnClick")
    check(#Social:Posts() == 0 and Home.openPost == nil, "board: post deleted")
    -- a regular member sees no New post button
    ns.db.guild.officerRank = -1
    Home:Refresh()
    check(not Social:CanPost() and not bc.newPost:IsShown() and bc.empty:GetText() == "No posts yet.",
        "board: members can't post")
    ns.db.guild.officerRank = nil

    -- group finder
    local gc = Home.groupCard
    STUB.Script(gc.post, "OnClick")
    check(comp.field1:IsShown() and comp.fieldMid:IsShown() and comp.labelMid:GetText() == "Looking for"
        and comp.label2:GetText():find("Description", 1, true), "lfg: compose asks what, who and a description")
    local _, f1t = STUB.rect(comp.field1)
    local _, fmt = STUB.rect(comp.fieldMid)
    local _, at = STUB.rect(comp.area)
    check(near(f1t - fmt, 50) and near(fmt - at, 50), "lfg: compose boxes evenly spaced")
    comp.field1:SetText("Deadmines")
    comp.fieldMid:SetText("tank + healer")
    comp.field2:SetText("Full clear, VanCleef for the chest piece. Bring water.")
    STUB.Script(comp.submit, "OnClick")
    check(Social:MyGroup().desc == "Full clear, VanCleef for the chest piece. Bring water.", "lfg: description saved")
    Home:Refresh()
    STUB.Script(gc.rows[1], "OnEnter")
    local tip = table.concat(GameTooltip.lines, "\n")
    check(GameTooltip.shown and GameTooltip.lines[1] == "Deadmines" and tip:find("Looking for | tank + healer", 1, true)
        and tip:find("Group | 1/5", 1, true) and GameTooltip.lines[#GameTooltip.lines] == Social:MyGroup().desc,
        "lfg: hover shows the details and the description")
    STUB.Script(gc.rows[1], "OnLeave")
    check(#Social:Groups() == 1 and gc.rows[1].text:GetText() == "Deadmines" and gc.rows[1].right:GetText() == "1/5"
        and gc.rows[1].right2:GetText() == "45m left" and gc.rows[1].sub:GetText():find("needs tank + healer", 1, true),
        "lfg: listing shows 1/5 and time left")
    check(gc.post.label:GetText() == "Update", "lfg: button becomes Update once you have a listing")
    STUB.Script(gc.post, "OnClick")
    check(comp.field1:GetText() == "Deadmines" and comp.fieldMid:GetText() == "tank + healer"
        and comp.field2:GetText():find("VanCleef", 1, true), "lfg: update starts from your listing")
    comp.field1:SetText("Stockades")
    STUB.Script(comp.submit, "OnClick")
    check(#Social:Groups() == 1 and Social:Groups()[1].what == "Stockades" and Social:Groups()[1].desc:find("VanCleef", 1, true),
        "lfg: update replaces your listing, description kept")
    STUB.Advance(600)
    Home:Refresh()
    check(gc.rows[1].right2:GetText() == "35m left", "lfg: time left counts down")
    -- group size follows your party
    STUB.party = { { name = "Raider03", class = "MAGE" }, { name = "Raider04", class = "ROGUE" } }
    STUB.Fire("GROUP_ROSTER_UPDATE")
    Home:Refresh()
    check(Social:MyGroup().size == 3 and gc.rows[1].right:GetText() == "3/5", "lfg: 3/5 once two join")
    table.insert(STUB.party, { name = "Raider05", class = "PRIEST" })
    table.insert(STUB.party, { name = "Raider06", class = "WARRIOR" })
    STUB.Fire("GROUP_ROSTER_UPDATE")
    Home:Refresh()
    check(gc.rows[1].right:GetText() == "5/5 full" and Social:IsFull(Social:MyGroup()), "lfg: full at 5/5")
    STUB.party = nil
    STUB.Fire("GROUP_ROSTER_UPDATE")
    check(Social:MyGroup().size == 1, "lfg: back to 1/5 when the party breaks up")
    -- someone asks to join: pop-up, invite, answer whispered back
    local myId = Social:MyGroup().id
    STUB.sent, STUB.invites = {}, {}
    STUB.Fire("CHAT_MSG_ADDON", "PogRaid", "Jwrong-id", "WHISPER", "Raider07-Realm")
    check(Social:RequestCount() == 0, "join: request for another listing ignored")
    STUB.Fire("CHAT_MSG_ADDON", "PogRaid", "J" .. myId, "GUILD", "Raider07-Realm")
    check(Social:RequestCount() == 0, "join: requests only count as whispers")
    STUB.Fire("CHAT_MSG_ADDON", "PogRaid", "J" .. myId, "WHISPER", "Raider07-Realm")
    local pop = ns.JoinPopup.frame
    check(Social:RequestCount() == 1 and pop:IsShown() and pop.text:GetText():find("Raider07", 1, true)
        and pop.text:GetText():find("wants to join your Stockades group", 1, true), "join: pop-up for the poster")
    Home:Refresh()
    check(gc.rows[1].right2:GetText() == "1 request", "join: listing counts requests")
    STUB.Fire("CHAT_MSG_ADDON", "PogRaid", "J" .. myId, "WHISPER", "Raider08-Realm")
    check(pop.more:GetText() == "+1 more", "join: more requests queue")
    STUB.Script(pop.yes, "OnClick")
    check(STUB.invites[1] == "Raider07" and STUB.sent[1].text == "K1" .. myId and STUB.sent[1].target == "Raider07"
        and STUB.sent[1].channel == "WHISPER", "join: Invite invites and tells them")
    check(pop:IsShown() and pop.text:GetText():find("Raider08", 1, true), "join: next request shows")
    STUB.Script(pop.no, "OnClick")
    check(STUB.sent[2].text == "K0" .. myId and #STUB.invites == 1 and not pop:IsShown(), "join: No thanks declines, no invite")
    -- 0.16.2: updating the listing keeps the requests waiting, and asks for the old listing still count
    STUB.sent, STUB.invites = {}, {}
    STUB.Fire("CHAT_MSG_ADDON", "PogRaid", "J" .. myId, "WHISPER", "Raider09-Realm")
    Social:PostGroup("Stockades", "a tank", "")
    local newId = Social:MyGroup().id
    check(newId ~= myId and Social:RequestCount() == 1 and pop:IsShown() and pop.text:GetText():find("Raider09", 1, true),
        "join: updating the listing keeps the request and its pop-up")
    STUB.Fire("CHAT_MSG_ADDON", "PogRaid", "J" .. myId, "WHISPER", "Raider10-Realm")
    check(Social:RequestCount() == 2, "join: someone who saw the listing before the update can still ask")
    STUB.Script(pop.yes, "OnClick")
    check(STUB.invites[1] == "Raider09" and STUB.sent[1].text == "K1" .. myId, "join: and Invite still invites them")
    -- a brand-new group: the last one's requests are gone, pop-up included
    Social:Remove("lfg", Social:MyGroup())
    Social:PostGroup("Deadmines", "", "")
    check(Social:RequestCount() == 0 and not pop:IsShown(), "join: a new group starts without the last one's requests")
    STUB.Fire("CHAT_MSG_ADDON", "PogRaid", "J" .. myId, "WHISPER", "Raider11-Realm")
    check(Social:RequestCount() == 0, "join: or asks for its old listings")
    Social:Remove("lfg", Social:MyGroup())
    Social:PostGroup("Stockades", "", "")
    -- asking to join someone else's listing
    STUB.sent = {}
    -- someone else's listing can be whispered
    local other = { id = "Mira-1-1", rev = ns.Now(), by = "Raider02-Realm", author = "Raider02-Realm", t = ns.Now(),
        what = "Scarlet Monastery", need = "dps", exp = ns.Now() + 1800 }
    ns.Sync:Apply(ns.Sync.collections.lfg, other)
    Home:Refresh()
    local told
    ChatFrame_SendTell = function(name) told = name end
    for _, row in ipairs(gc.rows) do
        if row.item and row.item.id == "Mira-1-1" then STUB.Script(row, "OnClick") end
    end
    Home.Whisper("Raider02-Realm")
    check(told == "Raider02", "lfg: whisper opens a tell to the poster")
    -- with the chat box to hand it's put on the whisper directly: a surname survives (Jake: "the whisper function isnt
    -- working on online now. opens up last chat, whatever it was")
    do
        local box = CreateFrame("EditBox")
        local active, header
        told = nil
        box.SetChatType, box.SetTellTarget, box.UpdateHeader = false, false, false -- (the older game's box has none of these)
        ChatEdit_ChooseBoxForSend = function() return box end
        ChatEdit_ActivateChat = function(b) active = b end
        ChatEdit_UpdateHeader = function(b) header = b end
        box:SetText("half a line")
        Home.Whisper("Flyne Lee")
        check(active == box and header == box and box.__attr.chatType == "WHISPER" and box.__attr.tellTarget == "Flyne Lee"
            and box:GetText() == "" and told == nil, "whisper: the chat box is put on a whisper to the full name, surname and all")
        Home.Whisper("Raider02-Realm")
        check(box.__attr.tellTarget == "Raider02", "whisper: (the realm comes off)")
        -- the newer game's boxes do it themselves
        local kind, who, drawn
        box.SetChatType = function(_, v) kind = v end
        box.SetTellTarget = function(_, v) who = v end
        box.UpdateHeader = function() drawn = true end
        header = nil
        Home.Whisper("Flyne Lee")
        check(kind == "WHISPER" and who == "Flyne Lee" and drawn and header == nil, "whisper: (or by the box's own methods)")
        -- no box to be had, or it goes wrong: the game's own way
        ChatEdit_ChooseBoxForSend = function() return nil end
        Home.Whisper("Flyne Lee")
        check(told == "Flyne Lee", "whisper: with no chat box it falls back to the game's own tell")
        told = nil
        ChatEdit_ChooseBoxForSend = function() error("no") end
        Home.Whisper("Flyne Lee")
        check(told == "Flyne Lee", "whisper: (and if the box goes wrong)")
        ChatEdit_ChooseBoxForSend, ChatEdit_ActivateChat, ChatEdit_UpdateHeader = nil, nil, nil
    end
    local theirs = ns.Sync:Store("lfg")["Mira-1-1"]
    check(Social:RequestJoin(theirs) and STUB.sent[#STUB.sent].text == "JMira-1-1" and STUB.sent[#STUB.sent].target == "Raider02",
        "join: request whispered to the poster")
    Home:Refresh()
    local theirRow
    for _, row in ipairs(gc.rows) do if row.item and row.item.id == "Mira-1-1" then theirRow = row end end
    check(theirRow and theirRow.right2:GetText() == "requested", "join: listing shows requested")
    STUB.printed = {}
    STUB.Fire("CHAT_MSG_ADDON", "PogRaid", "K0Mira-1-1", "WHISPER", "Raider02-Realm")
    check(printedContains("can't take you") and not Social.requested["Mira-1-1"], "join: decline reported")
    theirs.size, theirs.max = 5, 5
    check(not Social:RequestJoin(theirs), "join: full groups can't be requested")
    theirs.size, theirs.max = 1, 5
    -- online now: whisper and invite
    STUB.invites = {}
    local onlineRow = Home.onlineCard.rows[1]
    if onlineRow.item == ns.Sync:Me() then onlineRow = Home.onlineCard.rows[2] end
    local who = onlineRow.item
    Home.Invite(who)
    check(STUB.invites[1] == Ambiguate(who, "none"), "online: invite from the list")
    Social:Remove("lfg", Social:MyGroup())
    check(#Social:Groups() == 1 and Social:Groups()[1].id == "Mira-1-1", "lfg: close my group")
    STUB.sent = {}

    -- online now
    Home:Refresh()
    local rows = Home.onlineCard.rows
    local onlineNames = Home:OnlineList()
    check(#onlineNames == ns.Count(Roster.online) and rows[1].item == onlineNames[1], "home: online list")
    local newbieRow
    Home.onlineCard.offset = 999 -- lowest level sorts last: scroll to the end
    Home:Refresh()
    for _, r in ipairs(rows) do if r.item == "Newbie-Realm" then newbieRow = r end end
    local newbieText = newbieRow and newbieRow.right:GetText()
    Home.onlineCard.offset = 0
    Home:Refresh()
    check(newbieText == "Elwynn Forest  5", "home: online row shows zone and level")
    check(G.players[onlineNames[1]].level >= G.players[onlineNames[#onlineNames]].level, "home: online sorted by level")
    STUB.Script(rows[1], "OnEnter")
    check(GameTooltip.shown and GameTooltip.lines[1] == Ambiguate(rows[1].item, "short"), "home: hovering someone online shows their tooltip")
    STUB.Script(rows[1], "OnLeave")

    -- Show offline (Jake): the rest of the guild under who's online, with the level they were last seen at
    local tog = Home.onlineCard.toggle
    check(tog:IsShown() and tog.label:GetText() == "Show offline" and #Home:MemberList() == #onlineNames,
        "offline: a Show offline button, off by default")
    STUB.Script(tog, "OnClick")
    local members = Home:MemberList()
    local offlineNames = {}
    for i = #onlineNames + 1, #members do offlineNames[#offlineNames + 1] = members[i] end
    local everyoneOff = true
    for _, n in ipairs(offlineNames) do if Roster.online[n] or not G.players[n].inGuild then everyoneOff = false end end
    check(tog.label:GetText() == "Hide offline" and ns.db.settings.homeOffline == true and #offlineNames > 0 and everyoneOff
        and members[1] == onlineNames[1], "offline: online first, then guild members who are offline")
    local sorted = true
    for i = 2, #offlineNames do
        if (G.players[offlineNames[i - 1]].level or 0) < (G.players[offlineNames[i]].level or 0) then sorted = false end
    end
    check(sorted, "offline: highest level first")
    -- the first offline row on screen
    local offRow
    for _ = 1, 20 do
        for _, r in ipairs(rows) do if r:IsShown() and r.item and not Roster.online[r.item] then offRow = offRow or r end end
        if offRow then break end
        Home.onlineCard.offset = Home.onlineCard.offset + 2
        Home:Refresh()
    end
    local offP = offRow and G.players[offRow.item]
    check(offRow and offRow.right:GetText() == tostring(offP.level) and offRow.text:GetText():find("^|cff7a7a82")
        and offRow.pic.__desaturated, "offline: greyed out, with their level")
    local menu
    local realShow = ns.UI.ShowMenu
    ns.UI.ShowMenu = function(_, e) menu = e end
    STUB.Script(offRow, "OnClick", "LeftButton")
    ns.UI.ShowMenu = realShow
    local canWhisper = false
    for _, e in ipairs(menu or {}) do if e.text == "Whisper" or e.text == "Invite to group" then canWhisper = true end end
    check(not canWhisper, "offline: no whisper or invite for someone offline")
    STUB.Script(tog, "OnClick")
    check(tog.label:GetText() == "Show offline" and not ns.db.settings.homeOffline and #Home:MemberList() == #onlineNames
        and Home.onlineCard.offset == 0, "offline: and back to just who's online")

    -- feed, chat and loot rows
    check(Home.feedCard.rows[1].item == G.feed[1] and Home.feedCard.rows[1].right:GetText() ~= "", "home: activity rows with age")
    -- guild chat: newest on the bottom row, like the chat window; the wheel goes back
    local chat = Home.chatCard
    local lastRow = chat.rows[#chat.rows]
    check(chat.title:GetText() == "Guild chat" and lastRow.item == G.chat[1] and lastRow.text:GetText():find("spam 120", 1, true)
        and chat.rows[1].item == G.chat[#chat.rows], "home: guild chat reads down to the newest")
    STUB.Script(lastRow, "OnEnter")
    check(GameTooltip.lines[2] == "spam 120", "home: chat tooltip shows the full message")
    STUB.Script(chat, "OnMouseWheel", 1)
    check(chat.offset == 2 and lastRow.item == G.chat[3], "home: scrolling up goes back in chat")
    STUB.Script(chat, "OnMouseWheel", -1)
    check(chat.offset == 0 and lastRow.item == G.chat[1], "home: and down to the newest again")
    local savedChat = G.chat
    G.chat = { savedChat[1], savedChat[2] }
    Home:Refresh()
    check(lastRow.item == G.chat[1] and chat.rows[#chat.rows - 1].item == G.chat[2] and not chat.rows[1]:IsShown(),
        "home: a little chat sits at the bottom")
    G.chat = savedChat
    Home:Refresh()
    -- recent loot: blue and up, from anywhere, kept apart from the raid loot log
    check(ns.Attendance:Active() == nil, "home: (no raid night recording for these)")
    local logBefore = #ns.Loot:Entries()
    local seen = G.seenLoot
    local seenBefore = #seen
    STUB.Fire("CHAT_MSG_LOOT", "Newbie receives loot: " .. STUB.Link(20001, "Dungeon Blue", "0070dd") .. ".")
    STUB.Fire("CHAT_MSG_LOOT", "Newbie receives loot: " .. STUB.Link(20002, "Quest Green", "1eff00") .. ".")
    STUB.Fire("CHAT_MSG_LOOT", "You receive loot: " .. STUB.Link(20003, "World Epic") .. ".")
    STUB.Fire("ENCOUNTER_LOOT_RECEIVED", 1, 20003, STUB.Link(20003, "World Epic"), 1, "Jake", "HUNTER")
    check(#seen == seenBefore + 2 and seen[1].itemID == 20003 and seen[2].itemID == 20001, "home: blue and epic kept, green skipped, duplicate merged")
    check(seen[2].player == "Newbie-Realm" and seen[1].player == "Jake-Realm", "home: loot mapped to guild names")
    STUB.Fire("CHAT_MSG_LOOT", "Strangerdanger receives loot: " .. STUB.Link(20004, "Pug Blue", "0070dd") .. ".")
    check(#seen == seenBefore + 2, "home: loot for a pug in the group is skipped")
    table.insert(seen, 1, { t = ns.Now(), player = "Strangerdanger", itemID = 20005, link = STUB.Link(20005, "Old Pug Drop") })
    Home:Refresh()
    check(Home.lootCard.rows[1].item == seen[2], "home: pug drops saved by older versions are hidden")
    table.remove(seen, 1)
    check(#ns.Loot:Entries() == logBefore, "home: raid loot log untouched outside raid nights")
    Home:Refresh()
    check(Home.lootCard.rows[1].item == seen[1] and Home.lootCard.rows[1].text:GetText():find("World Epic", 1, true)
        and Home.lootCard.meta:GetText() == "", "home: recent loot card")
    STUB.Script(Home.lootCard.rows[1], "OnEnter")
    check(GameTooltip.link == seen[1].link, "home: loot row shows the item tooltip")
    for i = 1, 120 do STUB.Fire("CHAT_MSG_LOOT", "Newbie receives loot: " .. STUB.Link(21000 + i, "Blue " .. i, "0070dd") .. ".") end
    check(#seen == Home.LOOT_MAX and seen[1].itemID == 21120, "home: recent loot capped, newest first")

    -- ages
    check(Home.Ago(ns.Now() - 30) == "now" and Home.Ago(ns.Now() - 300) == "5m" and Home.Ago(ns.Now() - 7200) == "2h"
        and Home.Ago(ns.Now() - 3 * 86400) == "3d", "home: ages")

    -- layout: three columns from the top; the guild card heads the left one
    local pl, pt = STUB.rect(Home.page)
    local hl, ht, hw, hh = STUB.rect(Home.header)
    local fl, ft, fw, fh = STUB.rect(Home.feedCard)
    local ol, ot, ow, oh = STUB.rect(Home.onlineCard)
    local bl, bt, bw, bh = STUB.rect(Home.boardCard)
    local gl, gt, gw, gh = STUB.rect(Home.groupCard)
    local ll, lt, lw, lh = STUB.rect(Home.lootCard)
    local chl, cht, chw, chh = STUB.rect(Home.chatCard)
    local xl, xt, xw, xh = STUB.rect(Home.chatsCard)
    -- 0.16: Online now under the guild card; Activity, Guild chat and Recent loot share the bottom half;
    -- LFM and LFG split the right column's top half. 0.16.8: Chats has the bottom third of the message board's half.
    check(near(hl - pl, 12) and near(hw, fw) and near(pt - ht, 30) and near(hh, Home.layout.HEADER_H), "layout: the guild card tops the left column")
    check(near(ot, ht - hh - 8) and near(ot - oh, xt - xh) and near(bt, ht) and near(gt, ht),
        "layout: Online now under it, the other columns start at the top")
    check(near(xt, bt - bh - 8) and near(xl, bl) and near(xw, bw) and near(xh, Home.layout.CHATS_H) and near(bh, Home.layout.BOARD_H)
        and near(bh + 8 + xh, Home.layout.HALF_H) and xh < bh / 2 + 1 and xh > bh / 3, "layout: Chats under the message board, about a third of that half")
    local _, r1t = STUB.rect(Home.chatsCard.rows[1])
    local _, r3t, _, r3h = STUB.rect(Home.chatsCard.rows[#Home.chatsCard.rows])
    check(#Home.chatsCard.rows == 3 and near(xt - r1t, 30) and near((r3t - r3h) - (xt - xh), 4), "layout: three chat rows fill the card")
    check(Home.boardCard.visible == 2, "layout: the board shows two posts above it (it scrolls)")
    check(near(fl - pl, 12) and near(bl, fl + fw + 8) and near(gl, bl + bw + 8) and near(gl + gw, pl + 890), "layout: three columns, even gaps")
    local bottom = ns.PAGE_H - 12
    check(near(pt - (ft - fh), bottom) and near(pt - (cht - chh), bottom) and near(pt - (lt - lh), bottom), "layout: every column ends at the margin")
    local lfg = Home.groupCard.lfg
    local _, lgt, _, lgh = STUB.rect(lfg)
    check(near(ft, ot - oh - 8) and near(cht, xt - xh - 8) and near(ft, cht) and near(ft, lt) and near(fh, chh) and near(fh, lh)
        and near(hh + 8 + oh, bh + 8 + xh) and near(lgt, gt - gh - 8) and near(gh, lgh) and near(gh + 8 + lgh, bh + 8 + xh) and near(lt, lgt - lgh - 8),
        "layout: the halves line up across: Activity, Guild chat and Recent loot start together; LFM over LFG")
    check(near(chl, bl) and near(chw, bw) and Home.feedCard:IsShown() and Home.chatCard:IsShown()
        and Home.feedCard.title:GetText() == "Activity", "layout: Activity and guild chat each have their own card")

    Editor:ShowTab("boards")
end

-- Sapper Sweeper ---------------------------------------------------------------------------
do
    local Games = ns.Games
    local Sweeper = Games.Sweeper

    -- rules, without the UI
    local g = Sweeper.New(9, 9, 10)
    check(#g:Neighbors(1) == 3 and #g:Neighbors(41) == 8 and #g:Neighbors(9) == 3, "sweeper: corner and middle neighbours")
    g:Reveal(41)
    local mines = 0
    for i = 1, g.n do if g.mine[i] then mines = mines + 1 end end
    check(g.state == "playing" and mines == 10 and not g.mine[41], "sweeper: mines placed after the first click, which is safe")
    SlashCmdList.POGRAID("plans")
    check(Editor.currentTab == "boards" and Editor.tabButtons.boards.label:GetText() == "Raid", "tabs: /pog plans opens Raid Plans")
    local clear = true
    for _, j in ipairs(g:Neighbors(41)) do if g.mine[j] then clear = false end end
    check(clear and g.count[41] == 0 and g.opened > 1, "sweeper: first click opens an area (neighbours kept clear)")
    local okCounts = true
    for i = 1, g.n do
        local c = 0
        for _, j in ipairs(g:Neighbors(i)) do if g.mine[j] then c = c + 1 end end
        if c ~= g.count[i] then okCounts = false end
    end
    check(okCounts, "sweeper: every number counts its neighbouring sappers")
    local floodOk = true
    for i = 1, g.n do
        if g.open[i] and g.count[i] == 0 then
            for _, j in ipairs(g:Neighbors(i)) do if not g.open[j] then floodOk = false end end
        end
    end
    check(floodOk, "sweeper: flood fill opens around every empty tile")

    -- the first click is never a sapper, even on a crowded board (8 in 9)
    local safe = true
    for k = 1, 200 do
        local t = Sweeper.New(3, 3, 8)
        local pick = (k % 9) + 1
        if t:Reveal(pick) == "boom" then safe = false end
    end
    check(safe, "sweeper: first click safe on 200 crowded boards")

    -- a fixed board: one mine at cell 1 of a 3x3
    local f = Sweeper.New(3, 3, 1)
    f.mine[1] = true
    f.count = { 0, 1, 0, 1, 1, 0, 0, 0, 0 }
    f.state = "playing"
    f:ToggleFlag(1)
    check(f.flags == 1 and f:Left() == 0, "sweeper: skulls count down the sappers left")
    f:ToggleFlag(1)
    check(f.flags == 0 and not f.flag[1], "sweeper: right-click again removes the skull")
    f:Reveal(5)
    check(f.open[5] and f.opened == 1 and f.state == "playing", "sweeper: a number opens just itself")
    f:Chord(5)
    check(f.opened == 1, "sweeper: clicking a number without enough skulls does nothing")
    f:ToggleFlag(1)
    f:ToggleFlag(5)
    check(not f.flag[5], "sweeper: can't mark an open tile")
    f:Chord(5)
    check(f.state == "won" and f.opened == 8, "sweeper: clicking a satisfied number opens the rest, and wins")
    local l = Sweeper.New(3, 3, 1)
    l.mine[9] = true
    l.count = { 0, 0, 0, 0, 1, 1, 0, 1, 0 }
    l.state = "playing"
    l:Reveal(5)
    l:ToggleFlag(1)
    check(l:Chord(5) == "boom" and l.state == "lost" and l.boom == 9, "sweeper: chording with a wrong skull sets off a sapper")
    local l2 = Sweeper.New(3, 3, 1)
    l2.mine[9] = true
    l2.count = { 0, 0, 0, 0, 1, 1, 0, 1, 0 }
    l2.state = "playing"
    check(l2:Reveal(9) == "boom", "sweeper: clicking a sapper loses")
    l2:Reveal(1)
    l2:ToggleFlag(2)
    check(not l2.open[1] and not l2.flag[2] and l2.opened == 0, "sweeper: nothing opens or marks after a loss")
    local w = Sweeper.New(3, 3, 2)
    w.mine[1], w.mine[3] = true, true
    w.count = { 0, 2, 0, 1, 2, 1, 0, 0, 0 }
    w.state = "playing"
    w:Reveal(8)
    check(w.state == "playing" and w.opened == 6, "sweeper: flood fill stops at numbers")
    w:Reveal(2)
    check(w.state == "won" and w.flag[1] and w.flag[3] and w:Left() == 0, "sweeper: winning marks every sapper")

    -- the tab
    SlashCmdList.POGRAID("games")
    check(Editor.currentTab == "games" and Games.page:IsShown(), "games: /pog games opens the tab")
    Games:SetMode("sweeper") -- 0.16 opens on Wowdle
    Games:NewGame("apprentice")
    check(Games.cells[1].__clicks and Games.cells[1].__clicks[1] == "LeftButtonDown" and Games.cells[1].__clicks[2] == "RightButtonDown",
        "games: tiles act on the press, so fast clicks aren't lost")
    local cell = Games.cellSize
    local pl, pt = STUB.rect(Games.page)
    local bl, bt, bw, bh = STUB.rect(Games.board)
    local sl, st, sw = STUB.rect(Games.bar)
    -- 0.16: the board from the page's left edge, the leaderboard card filling the rest of the width
    local scl, sct, scw = STUB.rect(Games.scores)
    check(cell == 40 and near(bw, 9 * 40 + 4) and near(bl - pl, 12) and near(scl, bl + bw + 8) and near(scl + scw, pl + 902 - 12),
        "games: apprentice board at the left, big tiles, the leaderboard beside it")
    check(near(sl, bl) and near(sw, bw) and near(st - bt, 44 + 4 + 18 + 4), "games: status bar lines up above the board")
    local ml, mt, mw, mh = STUB.rect(Games.bar.message)
    check(Games.bar.message.__parent == Games.page and near(mt, st - 44 - 4) and near(mh, 18) and mt - mh >= bt + 4,
        "games: win/loss line has its own space between the bar and the board")
    check(Games.help == nil and ns.Gems.help == nil, "games: no instructions under the boards (Jake)")
    Games:NewGame("expert")
    bl, bt, bw, bh = STUB.rect(Games.board)
    check(near(bw, 30 * Games.cellSize + 4) and bl - pl >= 12 and bl + bw <= pl + 890 and pt - (bt - bh) <= ns.PAGE_H - 12 - 6,
        "games: expert fits above the help line")
    check(Games.cells[480]:IsShown() and Games.levelBtn.label:GetText() == "Expert", "games: 30x16 tiles")
    Games:NewGame("journeyman")
    check(not Games.cells[300]:IsShown() and Games.cells[256]:IsShown(), "games: extra tiles hidden on a smaller board")

    -- play through the UI
    STUB.Script(Games.cells[1], "OnClick", "RightButton")
    check(Games.game.flag[1] and Games.cells[1].icon:IsShown() and Games.cells[1].icon.__raidIcon == 8
        and Games.bar.left:GetText() == "39", "games: right-click marks a skull")
    STUB.Script(Games.cells[1], "OnClick", "RightButton")
    STUB.Script(Games.cells[137], "OnClick", "LeftButton")
    check(Games.game.state == "playing" and Games.started ~= nil and Games.page.__scripts.OnUpdate ~= nil, "games: first click starts the clock")
    local gg = Games.game
    local shownOk = true
    for i = 1, gg.n do
        local c = Games.cells[i]
        if gg.open[i] and gg.count[i] > 0 and c.num:GetText() ~= tostring(gg.count[i]) then shownOk = false end
        if not gg.open[i] and not c.lightT:IsShown() then shownOk = false end
    end
    check(shownOk, "games: open tiles show numbers, covered tiles stay raised")
    STUB.Advance(12)
    Games:RefreshBar()
    check(Games.bar.time:GetText() == "12s", "games: timer counts")
    -- step on a sapper
    local bomb
    for i = 1, gg.n do if gg.mine[i] then bomb = i break end end
    STUB.Script(Games.cells[bomb], "OnClick", "LeftButton")
    check(gg.state == "lost" and Games.cells[bomb].icon:IsShown() and Games.cells[bomb].bg.__color[1] > 0.5,
        "games: KABOOM, the sapper you hit glows red")
    check(Games.bar.message:GetText():find("KABOOM", 1, true) and Games.page.__scripts.OnUpdate == nil, "games: loss message, clock stops")
    local anyOther
    for i = 1, gg.n do if gg.mine[i] and i ~= bomb and Games.cells[i].icon:IsShown() then anyOther = true end end
    check(anyOther, "games: every sapper revealed after a loss")
    STUB.Script(Games.bar.face, "OnClick")
    check(Games.game ~= gg and Games.game.state == "ready" and Games.bar.time:GetText() == "0s", "games: the gnome starts a new game")

    -- win and best time
    Games:NewGame("apprentice")
    local win = Games.game
    STUB.Script(Games.cells[41], "OnClick", "LeftButton")
    STUB.Advance(30)
    for i = 1, win.n do
        if not win.mine[i] and not win.open[i] then STUB.Script(Games.cells[i], "OnClick", "LeftButton") end
    end
    check(win.state == "won" and ns.db.games.best.apprentice and math.abs(ns.db.games.best.apprentice - 30) < 1,
        "games: winning saves a best time")
    check(Games.bar.message:GetText():find("Cleared in 30s", 1, true) and Games.bar.message:GetText():find("new best", 1, true),
        "games: win message")
    Games:NewGame("apprentice")
    check(Games.bar.message:GetText():find("Best on Apprentice: 30s", 1, true), "games: best time shown under the bar between games")
    Games:NewGame("apprentice")
    STUB.Script(Games.cells[41], "OnClick", "LeftButton")
    STUB.Advance(90)
    for i = 1, Games.game.n do
        if not Games.game.mine[i] and not Games.game.open[i] then STUB.Script(Games.cells[i], "OnClick", "LeftButton") end
    end
    check(math.abs(ns.db.games.best.apprentice - 30) < 1 and not Games.bar.message:GetText():find("new best", 1, true),
        "games: a slower win keeps the best time")
    check(Games.FormatTime(75) == "1:15" and Games.FormatTime(9) == "9s", "games: time format")
    check(ns.db.games.level == "apprentice", "games: difficulty remembered")

    -- guild leaderboard
    local scores = ns.Sync:Store("scores")
    local mine = scores["Jake-Realm:apprentice"]
    check(mine and math.abs(mine.best - 30) < 1 and mine.author == "Jake-Realm", "leaderboard: your best is shared")
    local others = {
        { "Raider02-Realm", "apprentice", 18.4 }, { "Raider03-Realm", "apprentice", 55 }, { "Raider04-Realm", "expert", 301 },
    }
    for _, o in ipairs(others) do
        ns.Sync:Apply(ns.Sync.collections.scores, { id = o[1] .. ":" .. o[2], rev = ns.Now(), by = o[1], author = o[1],
            t = ns.Now() - 3600, level = o[2], best = o[3] })
    end
    check(not ns.Sync:Apply(ns.Sync.collections.scores, { id = "Raider05-Realm:apprentice", rev = ns.Now(), by = "Raider06-Realm",
        author = "Raider05-Realm", t = ns.Now(), level = "apprentice", best = 1 }), "leaderboard: can't post a time for someone else")
    check(not ns.Sync:Apply(ns.Sync.collections.scores, { id = "Raider05-Realm:legendary", rev = ns.Now(), by = "Raider05-Realm",
        author = "Raider05-Realm", t = ns.Now(), level = "legendary", best = 1 }), "leaderboard: unknown difficulty rejected")
    local board = Games:Leaderboard("apprentice")
    check(#board == 3 and board[1].author == "Raider02-Realm" and board[2].author == "Jake-Realm" and Games:Rank("apprentice", "Jake-Realm") == 2,
        "leaderboard: fastest first")
    Games:RefreshScores()
    check(Games.scoresBtn == nil and Games.scores:IsShown() and Games.board:IsShown() and Games.bar:IsShown(),
        "leaderboard: always beside the game, no button to swap")
    local col = Games.scores
    check(col.rows[1].name:GetText() == "Raider02" and col.rows[1].time:GetText() == "18.4s" and col.rows[1].rank:GetText() == "1.",
        "leaderboard: rows show rank and name")
    check(col.rows[2].mine:IsShown() and not col.rows[1].mine:IsShown(), "leaderboard: your row highlighted")
    Games:NewGame("expert")
    local expertTime = col.rows[1].time:GetText()
    Games:NewGame("journeyman")
    check(expertTime == "5:01" and col.empty:IsShown(), "leaderboard: shows the picked difficulty's times")
    Games:NewGame("apprentice")
    -- you outside the top rows: your place shows at the bottom
    for i = 1, 22 do
        local who = ("Speedy%02d-Realm"):format(i)
        ns.Sync:Apply(ns.Sync.collections.scores, { id = who .. ":apprentice", rev = ns.Now(), by = who, author = who,
            t = ns.Now(), level = "apprentice", best = 10 + i / 10 })
    end
    Games:RefreshScores()
    local last = col.rows[#col.rows]
    check(last:IsShown() and last.rank:GetText() == "24." and last.mine:IsShown(), "leaderboard: your rank shown below the top 20")
    -- beating your time: shared and ranked in the win message
    Games:NewGame("apprentice")
    check(Games.board:IsShown() and Games.scores:IsShown(), "leaderboard: picking a difficulty keeps the game in view")
    STUB.Script(Games.cells[41], "OnClick", "LeftButton")
    STUB.Advance(5)
    for i = 1, Games.game.n do
        if not Games.game.mine[i] and not Games.game.open[i] then STUB.Script(Games.cells[i], "OnClick", "LeftButton") end
    end
    check(math.abs(scores["Jake-Realm:apprentice"].best - 5) < 0.2 and Games.bar.message:GetText():find("#1 in the guild", 1, true),
        "leaderboard: new best shared and ranked")
    -- best times from before the leaderboard get shared
    ns.db.games.best.journeyman = 123.45
    Games:PublishAll()
    check(scores["Jake-Realm:journeyman"] and scores["Jake-Realm:journeyman"].best == 123.5, "leaderboard: older best times shared")
    local rev, sentBefore = scores["Jake-Realm:journeyman"].rev, #STUB.sent
    STUB.Advance(5)
    Games:PublishAll()
    check(scores["Jake-Realm:journeyman"].rev == rev and #STUB.sent == sentBefore, "leaderboard: nothing resent when unchanged")
    check(Games.FormatBest(18.44) == "18.4s" and Games.FormatBest(301) == "5:01", "leaderboard: time format")
    Editor:ShowTab("boards")
end

-- Demo data ------------------------------------------------------------------------------
do
    local G = ns.db.guild
    local realNights, realLoot, realSeen = #ns.Attendance:Sessions(), #ns.Loot:Entries(), #G.seenLoot
    SlashCmdList.POGRAID("attendance")
    SlashCmdList.POGRAID("demo")
    local nights = ns.Attendance:Sessions()
    check(#nights == realNights + 8 and #ns.Loot:Entries() > realLoot + 8 and #G.seenLoot > realSeen, "demo: nights, loot and recent drops added")
    local sum = ns.Attendance:Summary()
    local spread = {}
    for _, r in ipairs(sum.rows) do spread[math.floor(r.last8 * 4)] = true end
    check(ns.Count(spread) >= 3, "demo: attendance has a spread of percentages")
    local demoNight
    for _, s in ipairs(nights) do if s.demo then demoNight = s break end end
    check(demoNight and #demoNight.bosses == 10 and demoNight.stop - demoNight.start == 3 * 3600, "demo: nights have bosses and a length")
    local tags, withBoss = {}, 0
    for _, e in ipairs(ns.Loot:Entries()) do
        if e.demo then tags[e.tag] = true; if e.boss then withBoss = withBoss + 1 end end
    end
    check(tags.ms and tags.os and tags.de and withBoss > 8, "demo: loot has tags and bosses")
    STUB.printed = {}
    SlashCmdList.POGRAID("demo")
    check(printedContains("already in") and #ns.Attendance:Sessions() == realNights + 8, "demo: not added twice")
    SlashCmdList.POGRAID("loot")
    SlashCmdList.POGRAID("home")
    SlashCmdList.POGRAID("demo clear")
    check(#ns.Attendance:Sessions() == realNights and #ns.Loot:Entries() == realLoot and #G.seenLoot == realSeen,
        "demo: clear removes exactly the demo data")
    local leftover = false
    for _, p in pairs(G.players) do if p.demo then leftover = true end end
    check(not leftover, "demo: made-up raiders removed too")
    Editor:ShowTab("boards")
end

-- Visual polish ---------------------------------------------------------------------------
do
    local UI, Roster, Home, Att = ns.UI, ns.Roster, ns.Home, ns.Attendance
    SlashCmdList.POGRAID("roster")
    -- cards: fill, no outline
    for _, f in ipairs({ Roster.poolPanel, Roster.groupBoxes[1], Roster.benchBox }) do
        check(#f.edges == 0 and f.bg.__color[1] == UI.CARD[1], "polish: roster cards have a fill and no outline")
    end
    -- buttons: outlines, filled only when selected or primary
    local clearBtn
    for _, b in ipairs({ Roster.sizeButtons[10], Roster.sizeButtons[20] }) do
        if not b.selected then clearBtn = b end
    end
    check(clearBtn.bg.__color[4] == 0 and #clearBtn.edges == 4, "polish: ordinary buttons are outlines")
    local sel = Roster.sizeButtons[Roster:Current().size]
    check(sel.bg.__color[4] == 1, "polish: selected buttons fill")
    -- section titles
    check(Roster.groupBoxes[1].title:GetText() == "Group 1" and Roster.benchBox.title:GetText() == "Bench"
        and Roster.groupBoxes[1].title.__fontSize == 12, "polish: section titles as the game writes them, no capitals")
    -- empty groups: no 0/5, no stripes
    local r = Roster:Current()
    local emptyGroup
    for g = 1, Roster:Groups() do
        local any = false
        for s2 = 1, 5 do if r.groups[g][s2] then any = true end end
        if not any then emptyGroup = g end
    end
    if not emptyGroup then
        for s2 = 1, 5 do r.groups[4][s2] = nil end
        emptyGroup = 4
        Roster:Refresh()
    end
    check(Roster.groupBoxes[emptyGroup].count:GetText() == "", "polish: empty groups hide 0/5")
    local wellsOk = true
    for s2 = 1, 5 do
        local w = Roster.slots[emptyGroup][s2].well
        if not w or w.__color[1] ~= 0 or w.__color[4] < 0.2 then wellsOk = false end
    end
    check(wellsOk, "polish: empty groups show five dark spots")
    local fg, fs2
    for g = 1, Roster:Groups() do for s2 = 1, 5 do if r.groups[g][s2] then fg, fs2 = g, s2 end end end
    local fw = Roster.slots[fg][fs2].well
    check(fw.__color[1] == 1 and fw.__color[4] < 0.1, "polish: a filled spot is lighter")
    local wl, wt, ww, wh = STUB.rect(Roster.slots[fg][fs2])
    check(near(wh, 22), "polish: spots keep the 22px row")
    -- online is a dot, not a word
    Roster.search = nil
    Roster:RefreshPool()
    local dotRow, wordOnline
    for _, row in ipairs(Roster.poolRows) do
        if row.player and Roster.online[row.player] then dotRow = row end
        if row.note:GetText() == "online" then wordOnline = true end
    end
    check(dotRow and dotRow.dot:IsShown() and not wordOnline, "polish: a green dot marks who's online")
    -- scroll hints only when the list overflows
    local names = Roster:PoolNames()
    check((#names > Roster.poolVisible) == Roster.poolHint.tex:IsShown(), "polish: pool scroll hint when it overflows")
    Roster.searchBox:SetText("Raider01")
    STUB.Script(Roster.searchBox, "OnTextChanged")
    check(not Roster.poolHint.tex:IsShown(), "polish: no scroll hint for a short list")
    Roster.searchBox:SetText("")
    STUB.Script(Roster.searchBox, "OnTextChanged")
    local h = UI.ScrollHint(Roster.poolPanel, 2, 2)
    h:Set(0, 10, 40)
    local _, t0 = STUB.rect(h.tex)
    h:Set(30, 10, 40)
    local _, t1, _, hh = STUB.rect(h.tex)
    local _, pt2, _, ph = STUB.rect(Roster.poolPanel)
    check(near(hh, (ph - 4) / 4) and t1 < t0 and near((t1 - hh), pt2 - ph + 2), "polish: scroll hint size and position track the list")
    -- window close and home
    -- the classic look: the game's red round X, pressing down, glowing on hover
    local x = Editor.closeBtn
    check(x.bg == nil and x.label == nil and x.tex.__texture == ns.UI.FILES.close .. "Up" and x.tex.__w == 32
        and x.visualW == 20, "polish: close button is the game's red X (round, where the square atlas is missing)")
    STUB.Script(x, "OnMouseDown")
    local pressed = x.tex.__texture
    STUB.Script(x, "OnMouseUp")
    check(pressed == ns.UI.FILES.close .. "Down" and x.tex.__texture == ns.UI.FILES.close .. "Up", "polish: the X presses down")
    check(ns.Gear.window == nil or ns.Gear.window.close.tex ~= nil, "polish: Inspect has the red X too")
    -- where the client has it (Forever does), the square red X its own windows use
    local oldTex = C_Texture
    C_Texture = { GetAtlasInfo = function(name) if name:find("^RedButton") then return { width = 32, height = 32 } end end }
    local sq = ns.UI.CloseButton(CreateFrame("Frame"), 22, 22, function() end)
    STUB.Script(sq, "OnMouseDown")
    local sqDown = sq.tex.__atlas
    STUB.Script(sq, "OnMouseUp")
    C_Texture = oldTex
    check(sq.square and sq.tex.__atlas == "RedButton-Exit" and sq.tex.__w == 22 and sqDown == "RedButton-exit-pressed"
        and sq.visualW == 22, "polish: the square red X where the client has it, pressing down")
    -- the plain look keeps an X like the tabs
    ns.UI.classic = false
    local plain = ns.UI.CloseButton(CreateFrame("Frame"), 28, 30, function() end)
    ns.UI.classic = true
    check(plain.label:GetText() == "X" and plain.visualW == plain.label:GetStringWidth(), "polish: plain look, a plain X")
    SlashCmdList.POGRAID("home")
    check(#Home.header.edges == 0, "polish: home banner has no outline or accent line")
    STUB.motd = ""
    Home:Refresh()
    check(Home.header.motd.__textColor[2] < 0.6, "polish: empty message of the day is dim")
    STUB.motd = "Raid tonight"
    Home:Refresh()
    check(Home.header.motd.__textColor[2] > 0.8, "polish: a real message of the day is green")
    check(Home.feedCard.title:GetText() == "Activity" and Home.chatCard.title:GetText() == "Guild chat", "polish: Activity and Guild chat titles")
    check(Home.boardCard.title:GetText() == "Message board", "polish: home section titles")
    check((Home.onlineCard.meta:GetText() or "") == "", "polish: Online now doesn't repeat the guild card's count")
    STUB.motd = ""
    Editor:ShowTab("boards")
end

-- Ranked duels -----------------------------------------------------------------------------
do
    local Duels, Games = ns.Duels, ns.Games
    -- chess-style math
    check(math.abs(Duels.Expected(1200, 1200) - 0.5) < 1e-9, "elo: even match is 50/50")
    local a, b = Duels.Update(1200, 1200, true)
    check(math.abs(a - 1216) < 1e-9 and math.abs(b - 1184) < 1e-9, "elo: even win is +16 / -16")
    local up = Duels.Update(1200, 1400, true) - 1200
    local down = Duels.Update(1400, 1200, true) - 1400
    check(up > 24 and up < 25 and down > 7 and down < 8, "elo: upsets pay more than expected wins")
    -- reading the game's duel announcements
    local w, l = Duels:ParseResult("Jake has defeated Raider02 in a duel")
    check(w == "Jake" and l == "Raider02", "duel: knockout message read")
    w, l = Duels:ParseResult("Raider02 has fled from Jake in a duel")
    check(w == "Jake" and l == "Raider02", "duel: fleeing counts as a loss")
    check(Duels:ParseResult("Jake has come online.") == nil, "duel: other system messages ignored")

    -- the Games tab switch
    SlashCmdList.POGRAID("duels")
    check(Editor.currentTab == "games" and Games.mode == "duels" and Games.duelsView:IsShown()
        and not Games.board:IsShown() and not Games.levelBtn:IsShown(), "duels: /pog duels opens the Ranked Duels page")
    check(Games.modeTabs.duels.selected and not Games.modeTabs.sweeper.selected, "duels: page tabs")
    local card = Duels.card
    check(card.rating:GetText() == "1200" and card.rank:GetText():find("Unranked", 1, true), "duels: everyone starts at 1200")

    -- challenging your target
    STUB.sent, STUB.duels, STUB.printed = {}, {}, {}
    STUB.target = "Raider02"
    STUB.Script(card.challengeTarget, "OnClick")
    local out = Duels.outgoing
    check(out and STUB.sent[1].channel == "WHISPER" and STUB.sent[1].target == "Raider02"
        and STUB.sent[1].text == ("D1%d:%s"):format(out.t, out.id), "duels: challenge whispered")
    check(card.status:GetText():find("Waiting for", 1, true) and not card.challengeTarget:IsEnabled(), "duels: waiting, no second challenge")
    STUB.Fire("CHAT_MSG_ADDON", "PogRaid", "D21" .. out.id, "WHISPER", "Raider09-Realm")
    check(Duels.outgoing == out, "duels: answers from someone else ignored")
    STUB.Fire("CHAT_MSG_ADDON", "PogRaid", "D21" .. out.id, "WHISPER", "Raider02-Realm")
    check(Duels.agreed and Duels.agreed.challenger == "Jake-Realm" and card.send:IsShown(), "duels: accepted, Send duel appears")
    STUB.Script(card.send, "OnClick")
    check(STUB.duels[1] == "Raider02", "duels: Send duel sends the real duel")
    -- an unrelated duel doesn't count
    STUB.Fire("CHAT_MSG_SYSTEM", "Raider05 has defeated Raider06 in a duel")
    check(Duels.agreed ~= nil, "duels: other people's duels ignored")
    STUB.Fire("CHAT_MSG_SYSTEM", "Jake has defeated Raider02 in a duel")
    local store = ns.Sync:Store("duels")
    local myReport = store[out.id .. ":Jake-Realm"]
    check(myReport and myReport.winner == "Jake-Realm" and myReport.a == "Jake-Realm" and myReport.b == "Raider02-Realm"
        and Duels.agreed == nil, "duels: result reported")
    check(#Duels:Table().list == 0 and printedContains("waiting for Raider02"), "duels: one report isn't enough")
    -- the other player's addon confirms
    STUB.printed = {}
    ns.Sync:Apply(ns.Sync.collections.duels, { id = out.id .. ":Raider02-Realm", rev = ns.Now(), by = "Raider02-Realm",
        author = "Raider02-Realm", t = out.t, match = out.id, a = "Jake-Realm", b = "Raider02-Realm", winner = "Jake-Realm" })
    local tbl = Duels:Table()
    check(math.floor(tbl.players["Jake-Realm"].rating + 0.5) == 1216 and math.floor(tbl.players["Raider02-Realm"].rating + 0.5) == 1184,
        "duels: confirmed, ratings move")
    check(printedContains("ranked duel won: 1200 -> 1216 (+16)"), "duels: you're told your new rating")
    Duels:Refresh()
    check(card.rating:GetText() == "1216" and card.rank:GetText() == "Rank #1 of 2" and card.record:GetText() == "1 W  0 L  (100%)",
        "duels: your card")
    check(card.hist[1].text:GetText():find("Beat", 1, true) and card.hist[1].delta:GetText() == "+16", "duels: recent matches")
    local row1 = Duels.board.rows[1]
    check(row1.cells[2]:GetText() == "Jake" and row1.cells[3]:GetText() == "1216" and row1.cells[4]:GetText() == "1-0"
        and row1.cells[5]:GetText() == "100%" and row1.mine:IsShown(), "duels: leaderboard row")

    -- being challenged
    STUB.sent = {}
    STUB.Fire("CHAT_MSG_ADDON", "PogRaid", "D1" .. ns.Now() .. ":Raider03-1-1", "WHISPER", "Raider03-Realm")
    local pop = ns.DuelPopup.frame
    check(pop:IsShown() and pop.text:GetText():find("Raider03", 1, true) and pop.text:GetText():find("(1200)", 1, true),
        "duels: challenge pop-up with their rating")
    STUB.Fire("CHAT_MSG_ADDON", "PogRaid", "D1" .. ns.Now() .. ":Raider04-1-1", "WHISPER", "Raider04-Realm")
    check(STUB.sent[1].text == "D20Raider04-1-1" and STUB.sent[1].target == "Raider04", "duels: a second challenge is declined while busy")
    STUB.Script(pop.yes, "OnClick")
    check(STUB.sent[2].text == "D21Raider03-1-1" and Duels.agreed.challenger == "Raider03-Realm" and not pop:IsShown(), "duels: Accept agrees")
    STUB.printed = {}
    STUB.Fire("DUEL_REQUESTED", "Raider03")
    check(printedContains("this is your ranked duel"), "duels: the incoming duel is flagged as the ranked one")
    STUB.Fire("CHAT_MSG_SYSTEM", "Raider03 has fled from Jake in a duel")
    local r3 = store["Raider03-1-1:Jake-Realm"]
    check(r3 and r3.a == "Raider03-Realm" and r3.b == "Jake-Realm" and r3.winner == "Jake-Realm", "duels: the challenged side reports too")
    -- the other side says the opposite: doesn't count
    ns.Sync:Apply(ns.Sync.collections.duels, { id = "Raider03-1-1:Raider03-Realm", rev = ns.Now(), by = "Raider03-Realm",
        author = "Raider03-Realm", t = ns.Now(), match = "Raider03-1-1", a = "Raider03-Realm", b = "Jake-Realm", winner = "Raider03-Realm" })
    check(Duels:Table().players["Raider03-Realm"] == nil, "duels: disagreeing reports don't count")
    -- forged reports from someone who wasn't in the match
    check(not ns.Sync:Apply(ns.Sync.collections.duels, { id = "X:Raider09-Realm", rev = ns.Now(), by = "Raider09-Realm",
        author = "Raider09-Realm", t = ns.Now(), match = "X", a = "Raider05-Realm", b = "Raider06-Realm", winner = "Raider05-Realm" }),
        "duels: only the two players can report")
    -- decline + timeouts
    STUB.sent = {}
    STUB.Fire("CHAT_MSG_ADDON", "PogRaid", "D1" .. ns.Now() .. ":Raider05-1-1", "WHISPER", "Raider05-Realm")
    STUB.Script(pop.no, "OnClick")
    check(STUB.sent[1].text == "D20Raider05-1-1" and Duels.agreed == nil, "duels: Decline")
    STUB.printed = {}
    Duels:Challenge("Raider06")
    STUB.Advance(61)
    check(Duels.outgoing == nil and printedContains("didn't answer"), "duels: unanswered challenges time out")
    Duels.agreed = { id = "old", opp = "Raider07-Realm", challenger = "Jake-Realm", t = ns.Now(), expires = ns.Now() + 300 }
    STUB.Advance(301)
    check(not Duels:Busy(), "duels: agreements expire")

    -- Home: challenge from Online now
    local onlineEntries
    local realShow = ns.UI.ShowMenu
    ns.UI.ShowMenu = function(_, e) onlineEntries = e end
    SlashCmdList.POGRAID("home")
    for _, row in ipairs(ns.Home.onlineCard.rows) do
        if row.item and row.item ~= ns.Sync:Me() then STUB.Script(row, "OnClick", "LeftButton") break end
    end
    ns.UI.ShowMenu = realShow
    check(onlineEntries and onlineEntries[#onlineEntries].text == "Challenge to a ranked duel", "duels: challenge from Online now")
    SlashCmdList.POGRAID("games")
    Games:SetMode("sweeper")
    check(Games.board:IsShown() and not Games.duelsView:IsShown() and Games.levelBtn:IsShown(), "duels: back to Sapper Sweeper")
    STUB.target = nil
    STUB.sent = {}
    Editor:ShowTab("boards")
end

-- Settings, minimap button, version check -------------------------------------------------
do
    local Settings, MB, Version = ns.Settings, ns.MinimapButton, ns.Version
    -- minimap button
    local b = MB.button
    check(b and b:IsShown() and b.icon.__texture:find("logo", 1, true), "minimap: gnome button on the minimap")
    local played = {}
    local realPlay = PlaySound
    PlaySound = function(id) table.insert(played, id) end
    STUB.Script(b, "OnClick", "LeftButton")
    check(Editor.frame:IsShown() and Editor.currentTab == "home", "minimap: left-click opens Pog Raid")
    STUB.Script(b, "OnClick", "LeftButton")
    check(not Editor.frame:IsShown(), "minimap: left-click again closes it")
    local menu
    local realShow = ns.UI.ShowMenu
    ns.UI.ShowMenu = function(_, e) menu = e end
    STUB.Script(b, "OnClick", "RightButton")
    ns.UI.ShowMenu = realShow
    check(menu[2].text == "Kill on sight list" and menu[3].text == "Guildies on the map: on" and menu[4].text == "Settings"
        and menu[5].text == "Hide minimap button", "minimap: right-click menu")
    STUB.printed = {}
    menu[5].func()
    check(not b:IsShown() and ns.db.settings.minimap.hide and printedContains("/pog minimap"), "minimap: hide, and how to bring it back")
    SlashCmdList.POGRAID("minimap")
    check(b:IsShown() and not ns.db.settings.minimap.hide, "minimap: /pog minimap brings it back")
    -- dragging moves it around the ring
    local mx, my = Minimap:GetCenter()
    STUB.cursorX, STUB.cursorY = mx + 50, my
    STUB.Script(b, "OnDragStart")
    STUB.Script(b, "OnUpdate")
    STUB.Script(b, "OnDragStop")
    check(math.abs(ns.db.settings.minimap.angle - 0) < 0.01 and b.__scripts.OnUpdate == nil, "minimap: drag sets the angle")
    local bx, by = b:GetCenter()
    check(math.abs(bx - (mx + 75)) < 0.01 and math.abs(by - my) < 0.01, "minimap: button sits on the ring")
    PogRaid_OnAddonCompartmentClick()
    check(Editor.frame:IsShown(), "minimap: also in Blizzard's AddOns menu")

    -- settings tab
    SlashCmdList.POGRAID("settings")
    check(Editor.currentTab == "settings" and Settings.page:IsShown(), "settings: /pog settings opens the tab")
    local checks = Settings.checks
    check(checks[1].checked and checks[2].checked and checks[3].checked and checks[4].checked, "settings: everything on by default")
    STUB.Script(checks[1], "OnClick")
    check(not b:IsShown() and not checks[1].checked, "settings: minimap checkbox hides the button")
    STUB.Script(checks[1], "OnClick")
    check(b:IsShown(), "settings: and shows it again")
    -- sounds
    played = {}
    ns.Sound("RAID_WARNING")
    STUB.Script(checks[2], "OnClick")
    ns.Sound("RAID_WARNING")
    local warnings = 0
    for _, id in ipairs(played) do if id == SOUNDKIT.RAID_WARNING then warnings = warnings + 1 end end
    check(warnings == 1 and ns.db.settings.sounds == false, "settings: sounds can be turned off")
    STUB.Script(checks[2], "OnClick")
    PlaySound = realPlay
    -- join pop-ups off: a chat note instead
    STUB.Script(checks[3], "OnClick")
    STUB.party = nil
    ns.Social:PostGroup("Wailing Caverns", "healer")
    STUB.printed = {}
    STUB.Fire("CHAT_MSG_ADDON", "PogRaid", "J" .. ns.Social:MyGroup().id, "WHISPER", "Raider07-Realm")
    check(printedContains("wants to join your group") and not (ns.JoinPopup.frame and ns.JoinPopup.frame:IsShown() and #ns.JoinPopup.queue > 0),
        "settings: join requests as a chat note when pop-ups are off")
    STUB.Script(checks[3], "OnClick")
    ns.Social:Remove("lfg", ns.Social:MyGroup())
    wipe(ns.Social.requests)
    -- duel challenges off: declined automatically
    STUB.Script(checks[4], "OnClick")
    STUB.sent = {}
    STUB.Fire("CHAT_MSG_ADDON", "PogRaid", "D1" .. ns.Now() .. ":Raider08-1-1", "WHISPER", "Raider08-Realm")
    check(STUB.sent[1] and STUB.sent[1].text == "D20Raider08-1-1", "settings: duel challenges declined when turned off")
    STUB.Script(checks[4], "OnClick")

    -- officer ranks: default is the top two ranks
    local ranks = Settings.officers.ranks
    check(ranks[1].label:GetText() == "Guild Master" and ranks[1].checked and ranks[2].checked and not ranks[3].checked,
        "officers: guild master and the next rank by default")
    check(not ranks[1].enabled, "officers: the guild master's rank can't be unticked")
    check(not ns.Sync:IsOfficer("Raider03-Realm"), "officers: raiders aren't officers by default")
    STUB.Script(ranks[3], "OnClick")
    check(ns.Sync:IsOfficer("Raider03-Realm") and ns.Sync:Store("config").officers.ranks == "0,1,2", "officers: an officer adds a rank")
    STUB.Script(ranks[3], "OnClick")
    check(not ns.Sync:IsOfficer("Raider03-Realm"), "officers: and removes it")
    -- a guild's ranks needn't run from the top down: until the guild chooses, a rank called Officer is one wherever
    -- it sits (Jake: "it says only an officer can take it off, but i am an officer". His guild: Member above Officer)
    do
        local store = ns.Sync:Store("config")
        local keep, keepRanks = store.officers, STUB.ranks
        store.officers = nil
        STUB.ranks = { "Guild Master", "Veteran", "Member", "Officer", "Initiate", "Senior officers" }
        local S = ns.Sync
        check(S:RankIsOfficer(0) and S:RankIsOfficer(1) and not S:RankIsOfficer(2) and S:RankIsOfficer(3) and not S:RankIsOfficer(4) and S:RankIsOfficer(5)
            and not S:RankIsOfficer(9), "officers: until the guild chooses, a rank with officer in its name counts, wherever it sits")
        local me = ns.db.guild.players[S:Me()]
        local myRank = me.rankIndex
        me.rankIndex = 3
        check(S:AmOfficer() and S:IsOfficer(S:Me()), "officers: so someone of that rank is one")
        me.rankIndex = 2
        check(not S:AmOfficer(), "officers: (and a Member above them isn't)")
        me.rankIndex = 3
        Settings:Refresh()
        check(ranks[1].checked and ranks[2].checked and not ranks[3].checked and ranks[4].checked and not ranks[5].checked and ranks[6].checked,
            "officers: Settings ticks the same ranks")
        -- the first choice starts from those, and from then on the choice is the whole of it
        STUB.Script(ranks[3], "OnClick")
        check(store.officers.ranks == "0,1,2,3,5", "officers: the first change keeps the ranks that counted")
        Settings:SetOfficerRank(5, false)
        check(store.officers.ranks == "0,1,2,3" and not S:RankIsOfficer(5), "officers: and once chosen, a rank's name counts for nothing")
        me.rankIndex = myRank
        store.officers, STUB.ranks = keep, keepRanks
        ns.Sync.index = nil
        Settings:Refresh()
    end
    check(not ns.Sync:Apply(ns.Sync.collections.config, { id = "officers", rev = ns.Now() + 99, by = "Raider03-Realm",
        author = "Raider03-Realm", t = ns.Now(), ranks = "0,1,2,3" }), "officers: a non-officer can't change them")
    -- forged records (0.16.1): any guildie's addon can relay a record claiming any "by"
    local G = ns.db.guild
    check(G.fullScan and not ns.Sync:IsOfficer("Madeup-Realm"), "officers: once the whole roster is read, a made-up name is no officer")
    check(not ns.Sync:Apply(ns.Sync.collections.config, { id = "officers", rev = ns.Now() + 99, by = "Madeup-Realm",
        author = "Madeup-Realm", t = ns.Now(), ranks = "0,1,2,3,4" }), "officers: so a made-up officer can't hand out officer ranks")
    G.fullScan = nil
    check(ns.Sync:IsOfficer("Madeup-Realm"), "officers: before the roster is read, unknown names get the benefit of the doubt")
    G.fullScan = true
    local r02 = G.players["Raider02-Realm"]
    local r02In, r02Rank = r02.inGuild, r02.rankIndex
    r02.inGuild, r02.rankIndex = false, 1
    check(not ns.Sync:IsOfficer("Raider02-Realm"), "officers: an officer who left the guild is no officer")
    r02.inGuild = true
    check(ns.Sync:IsOfficer("Raider02-Realm"), "officers: (an officer in the guild is one)")
    r02.inGuild, r02.rankIndex = r02In, r02Rank
    local function post(rev, t)
        return { id = "future-post", rev = rev, t = t or ns.Now(), by = "Jake-Realm", author = "Jake-Realm", title = "Hi", body = "" }
    end
    check(not ns.Sync:Apply(ns.Sync.collections.posts, post(ns.Now() + 3600)), "sync: a record stamped in the future is refused (it could never be replaced)")
    check(not ns.Sync:Apply(ns.Sync.collections.posts, post(ns.Now(), ns.Now() + 3600)), "sync: so is one created in the future")
    check(ns.Sync:Apply(ns.Sync.collections.posts, post(ns.Now() + 60)), "sync: a minute of clock difference is fine")
    local gone = post(ns.Now() + 61)
    gone.deleted = true
    check(ns.Sync:Apply(ns.Sync.collections.posts, gone) and ns.Sync:Store("posts")["future-post"].deleted, "sync: (and it can be deleted)")
    -- a member sees the list but can't change it
    local myP = ns.db.guild.players["Jake-Realm"]
    local realRank = myP.rankIndex
    myP.rankIndex = 3
    Settings:Refresh()
    check(not ranks[2].enabled and Settings.officers.note == nil, "officers: read-only for members, no explanation line")
    myP.rankIndex = realRank
    Settings:Refresh()

    -- version check
    STUB.sent, STUB.printed = {}, {}
    Version:Announce()
    check(#STUB.sent == 1 and STUB.sent[1].text == "V" .. ns.VERSION and STUB.sent[1].channel == "GUILD", "version: one tiny guild message")
    STUB.sent = {}
    STUB.Fire("CHAT_MSG_ADDON", "PogRaid", "V0.9.0", "GUILD", "Raider02-Realm")
    check(#STUB.sent == 1 and STUB.sent[1].text == "W" .. ns.VERSION and STUB.sent[1].target == "Raider02", "version: one whispered reply")
    STUB.Fire("CHAT_MSG_ADDON", "PogRaid", "V0.9.0", "GUILD", "Raider02-Realm")
    check(#STUB.sent == 1, "version: doesn't answer the same person twice in a row")
    STUB.Advance(601)
    STUB.sent = {}
    STUB.Fire("CHAT_MSG_ADDON", "PogRaid", "V0.9.0", "GUILD", "Raider02-Realm")
    check(#STUB.sent == 1, "version: answers again after a relog (10 minutes later)")
    STUB.Fire("CHAT_MSG_ADDON", "PogRaid", "W99.0.0", "WHISPER", "Raider03-Realm")
    STUB.Fire("CHAT_MSG_ADDON", "PogRaid", "Wgarbage", "WHISPER", "Raider04-Realm")
    check(printedContains("newer Pog Guild Tools (99.0.0)") and Version.seen["Raider04-Realm"] == nil, "version: newer version noticed, junk ignored")
    STUB.printed = {}
    STUB.Fire("CHAT_MSG_ADDON", "PogRaid", "W99.1.0", "WHISPER", "Raider05-Realm")
    check(not printedContains("newer Pog Raid"), "version: the update note shows once")
    ns.Sync:OnPayload("S0000abcd:3:0.8.0", "Raider06-Realm")
    check(Version.seen["Raider06-Realm"] == "0.8.0", "version: picked up from the sync check-in for free")
    check(Version.Compare("0.10.0", "0.9.0") == 1 and Version.Compare("1.2.3", "1.2.3") == 0 and Version.Compare("x", "1.0.0") == nil,
        "version: compares numbers, not text")
    Settings:Refresh()
    local who = Settings.who
    local found, colour = {}, {}
    for _, row in ipairs(who.rows) do
        if row:IsShown() then found[row.name:GetText()], colour[row.name:GetText()] = row.version:GetText(), row.version.__textColor end
    end
    -- 0.16: an old version is a quieter colour, not "(update)"
    check(found["Raider02"] == "0.9.0" and found["Raider05"] == "99.1.0" and colour["Raider02"][2] < colour["Raider05"][2],
        "version: who has it, old versions in a quieter colour")
    check(who.mine:GetText() == "You: " .. ns.VERSION, "version: your own version shown")
    STUB.sent = {}
    Editor:ShowTab("boards")
end

-- Gem Cutter --------------------------------------------------------------------------------
do
    local Gems, Games = ns.Gems, ns.Games
    local function line(t) return table.concat(t, ",") end
    local out, gained, moved = Gems.SlideLine({ 1, 1, 1, 1 })
    check(line(out) == "2,2,0,0" and gained == 8 and moved, "gems: four in a row make two")
    out, gained = Gems.SlideLine({ 1, 0, 1, 2 })
    check(line(out) == "2,2,0,0" and gained == 4, "gems: a new merge doesn't merge again in the same move")
    out = Gems.SlideLine({ 3, 3, 3, 0 })
    check(line(out) == "4,3,0,0", "gems: three alike merge the first pair")
    out, gained, moved = Gems.SlideLine({ 1, 2, 3, 4 })
    check(not moved and gained == 0, "gems: nothing to slide, no move")
    local b = Gems.Board.New({ 1, 0, 0, 1,  0, 0, 0, 0,  0, 0, 0, 0,  2, 0, 0, 0 })
    check(b:Move("right") and b.cells[4] == 2 and b.cells[16] == 2 and b.score == 4, "gems: slide right")
    check(b:Move("up") and b.cells[4] == 3 and b.cells[16] == 0 and b.score == 12, "gems: slide up merges down the column")
    check(not b:Move("up"), "gems: no change, no move")
    local full = Gems.Board.New({ 1, 2, 1, 2,  2, 1, 2, 1,  1, 2, 1, 2,  2, 1, 2, 1 })
    check(not full:CanMove() and full:Spawn() == nil, "gems: full board with no pairs is game over")
    local e = Gems.Board.New()
    local i = e:Spawn()
    check(i and (e.cells[i] == 1 or e.cells[i] == 2), "gems: new gems are Rough Stone or Malachite")
    check(Gems.Name(11) == "Large Opal" and Gems.Name(15) == "Black Diamond", "gems: gem names")

    -- the page
    SlashCmdList.POGRAID("gems")
    check(Games.mode == "gems" and Games.views.gems:IsShown() and not Games.board:IsShown() and Games.modeTabs.gems.selected,
        "gems: /pog gems opens Gem Cutter")
    local filled = 0
    for _, v in ipairs(Gems.board.cells) do if v > 0 then filled = filled + 1 end end
    check(filled == 2 and Gems.side.score.value:GetText() == "0", "gems: a new game starts with two gems")
    -- keyboard only while hovering the board
    local bf = Gems.boardFrame
    check(not bf.__keyboard, "gems: keys aren't captured until you hover the board")
    STUB.Script(bf, "OnEnter")
    Gems.board = Gems.Board.New({ 1, 1, 0, 0,  0, 0, 0, 0,  0, 0, 0, 0,  0, 0, 0, 0 })
    STUB.Script(bf, "OnKeyDown", "LEFT")
    check(bf.__keyboard and Gems.board.cells[1] == 2 and Gems.board.score == 4 and bf.__propagate == false, "gems: arrow keys play")
    STUB.Script(bf, "OnKeyDown", "ENTER")
    check(bf.__propagate == true, "gems: other keys pass through to the game")
    STUB.Script(bf, "OnLeave")
    check(bf.__keyboard == false, "gems: keys released when the mouse leaves")
    -- a pull with the mouse over the board: combat starting gives the keys back
    STUB.Script(bf, "OnEnter")
    STUB.Script(bf, "OnKeyDown", "LEFT")
    check(bf.__keyboard and bf.__propagate == false, "gems: (hovering, after an arrow key)")
    STUB.blocked = nil
    STUB.Fire("PLAYER_REGEN_DISABLED")
    STUB.combat = true
    local okKey = pcall(STUB.Script, bf, "OnKeyDown", "1")
    local okLeave = pcall(STUB.Script, bf, "OnLeave")
    local okEnter = pcall(STUB.Script, bf, "OnEnter")
    check(bf.__keyboard == false and bf.__propagate == true and okKey and okLeave and okEnter and not STUB.blocked,
        "gems: combat starting gives every key back to the game, and the board stays out of it")
    STUB.combat = false
    STUB.Fire("PLAYER_REGEN_ENABLED")
    -- drag
    local before = Gems.board.score
    Gems.board = Gems.Board.New({ 0, 0, 0, 0,  0, 0, 0, 0,  0, 0, 0, 0,  0, 0, 1, 1 })
    STUB.cursorX, STUB.cursorY = 300, 300
    STUB.Script(bf, "OnMouseDown")
    STUB.cursorX = 380
    STUB.Script(bf, "OnMouseUp")
    check(Gems.board.cells[16] == 2, "gems: dragging right slides right")
    -- tiles show the gem
    Gems:Refresh()
    check(Gems.tiles[16].name:GetText() == "Malachite" and Gems.tiles[16].icon:IsShown(), "gems: tiles show the gem and its name")
    -- the Large Opal moment and game over
    Gems.board = Gems.Board.New({ 10, 10, 0, 0,  0, 0, 0, 0,  0, 0, 0, 0,  0, 0, 0, 0 })
    Gems.over, Gems.announcedWin = nil, nil
    Gems:Move("left")
    check(Gems.board.cells[1] == 11 and Gems.side.message:GetText():find("Large Opal", 1, true), "gems: cutting a Large Opal is celebrated")
    -- after this move no gem that drops in can match a neighbour, so it's truly stuck
    Gems.board = Gems.Board.New({ 3, 4, 3, 4,  4, 3, 4, 3,  3, 4, 3, 4,  5, 6, 7, 7 })
    Gems.over = nil
    Gems:Move("right")
    check(Gems.over and Gems.side.message:GetText():find("Out of moves", 1, true), "gems: game over when no moves remain")
    -- best score kept, shared, shown
    local rec = ns.Sync:Store("gems")["Jake-Realm"]
    check(rec and rec.best >= 2048 and rec.tier >= 11 and ns.db.games.gems.best == rec.best, "gems: best score shared with the guild")
    ns.Sync:Apply(ns.Sync.collections.gems, { id = "Raider02-Realm", rev = ns.Now(), by = "Raider02-Realm", author = "Raider02-Realm",
        t = ns.Now(), best = 99999, tier = 13 })
    check(not ns.Sync:Apply(ns.Sync.collections.gems, { id = "Raider03-Realm", rev = ns.Now(), by = "Raider04-Realm",
        author = "Raider03-Realm", t = ns.Now(), best = 5, tier = 1 }), "gems: nobody posts a score for someone else")
    Gems:Refresh()
    local rows = Gems.side.rows
    check(rows[1].name:GetText() == "Raider02" and rows[1].score:GetText() == "99999" and rows[2].mine:IsShown(), "gems: guild leaderboard")
    -- a game in progress survives a reload
    Gems:NewGame()
    Gems.board.cells[5] = 7
    Gems:Save()
    Gems.board = nil
    Gems:Load()
    check(Gems.board.cells[5] == 7, "gems: game restored after a reload")
end

-- Wowdle --------------------------------------------------------------------------------------
do
    local W, Games = ns.Wowdle, ns.Games
    check(W.Score("TOTEM", "TOTEM") == "ggggg", "wowdle: all green")
    check(W.Score("MOTTO", "TOTEM") == "yggyx", "wowdle: repeated letters scored like the original")
    check(W.Score("EEEEE", "TOTEM") == "xxxgx", "wowdle: a letter counts only as often as it appears")
    local bad = {}
    for _, word in ipairs(W.WORDS) do if #word ~= 5 or word:find("[^A-Z]") then bad[#bad + 1] = word end end
    check(#bad == 0 and #W.WORDS >= 100, "wowdle: every word is five letters")
    local day = W:Day()
    check(W:Word(day) == W:Word(day) and W:Word(day) ~= W:Word(day + 1), "wowdle: one word per day, different tomorrow")
    -- daily reset moves the day boundary
    local realReset = C_DateAndTime
    C_DateAndTime = { GetSecondsUntilDailyReset = function() return 3600 end }
    local dayWithReset = W:Day()
    C_DateAndTime = realReset
    check(type(dayWithReset) == "number", "wowdle: day follows the daily reset when the game knows it")

    local wl = STUB.rect(Games.modeTabs.wowdle)
    local gpl = STUB.rect(Games.page)
    local sl = STUB.rect(Games.modeTabs.sweeper)
    local _, _, ww = STUB.rect(Games.modeTabs.wowdle)
    check(Games.MODES[1].key == "wowdle" and near(wl - gpl, 12) and near(sl, wl + ww + ns.UI.SUBTAB_GAP)
        and Games.modeTabs.wowdle.glow ~= nil, "games: Wowdle is the first game tab, talent-window tabs")
    local savedMode = ns.db.games.mode
    ns.db.games.mode = nil
    Games:SetMode(nil)
    check(Games.mode == "wowdle", "games: opens on Wowdle when no game was picked")
    ns.db.games.mode = savedMode
    ns.Editor:ShowTab("home") -- (/pog wowdle toggles: from another tab it opens Wowdle)
    SlashCmdList.POGRAID("wowdle")
    check(Games.mode == "wowdle" and Games.views.wowdle:IsShown() and W.input.__focus, "wowdle: /pog wowdle opens it, ready to type")
    local answer = W:Word(W:Current().day)
    -- typing
    W.input:SetText("to1tx")
    STUB.Script(W.input, "OnTextChanged", true)
    check(W.typed == "TOTX" and W.tiles[1][3].letter:GetText() == "T", "wowdle: typing fills the row, letters only")
    STUB.Script(W.delKey, "OnClick")
    check(W.typed == "TOT", "wowdle: delete key")
    STUB.Script(W.enterKey, "OnClick")
    check(#W:Current().guesses == 0 and W.status:GetText():find("Needs " .. #answer .. " letters", 1, true), "wowdle: short guesses refused")
    -- two wrong guesses then the answer
    local wrong = answer == "QQQQQ" and "ZZZZZ" or "QQQQQ"
    for _, g in ipairs({ wrong, wrong }) do
        W.typed = ""
        for k = 1, 5 do STUB.Script(W.keys[g:sub(k, k)], "OnClick") end
        STUB.Script(W.enterKey, "OnClick")
    end
    check(#W:Current().guesses == 2 and W.tiles[1][1].letter:GetText() == "Q", "wowdle: guesses go in row by row")
    local out, open = W.KEY_OUT, W.KEY_OPEN
    local qIn = answer:find("Q", 1, true)
    local q, m = W.keys.Q, W.keys.M
    if not qIn then
        check(q.bg.__color[1] == out.fill[1] and q.label.__alpha == out.alpha and q.edges[1].__color[1] == out.edge[1],
            "wowdle: a letter ruled out sinks away (dark, faint)")
    end
    if not answer:find("M", 1, true) then
        check(m.bg.__color[1] == open.fill[1] and (m.label.__alpha or 1) == 1 and m.edges[1].__color[1] == open.edge[1]
            and open.fill[1] > out.fill[1] + 0.2, "wowdle: a letter not tried yet stands out")
    end
    W.input:SetText(answer:lower())
    STUB.Script(W.input, "OnTextChanged", true)
    STUB.Script(W.input, "OnEnterPressed")
    check(W:State() == "won" and W.status:GetText():find("Solved in 3", 1, true) and not W.input.__focus, "wowdle: solved in three")
    check(ns.db.games.wowdle.history[W:Current().day] == 3, "wowdle: result saved")
    local rec = ns.Sync:Store("wowdle")["Jake-Realm:" .. W:Current().day]
    check(rec and rec.n == 3 and rec.pat == W:Pattern() and not rec.pat:find("[A-Z]"), "wowdle: result shared, colours only")
    check(W:Guess("ABCDE") == "done", "wowdle: no more guesses after solving")
    -- today in the guild
    ns.Sync:Apply(ns.Sync.collections.wowdle, { id = "Raider02-Realm:" .. W:Current().day, rev = ns.Now(), by = "Raider02-Realm",
        author = "Raider02-Realm", t = ns.Now(), day = W:Current().day, n = 2, pat = "xygxx,ggggg" })
    ns.Sync:Apply(ns.Sync.collections.wowdle, { id = "Raider03-Realm:" .. W:Current().day, rev = ns.Now(), by = "Raider03-Realm",
        author = "Raider03-Realm", t = ns.Now(), day = W:Current().day, n = 7, pat = "xxxxx,xxxxx,xxxxx,xxxxx,xxxxx,xxxxx" })
    check(not ns.Sync:Apply(ns.Sync.collections.wowdle, { id = "Raider04-Realm:" .. W:Current().day, rev = ns.Now(),
        by = "Raider04-Realm", author = "Raider04-Realm", t = ns.Now(), day = W:Current().day, n = 3, pat = "TOTEM" }),
        "wowdle: shared results can't carry letters")
    W:Refresh()
    local rows = W.side.rows
    check(rows[1].name:GetText() == "Raider02" and rows[1].score:GetText() == "2/6" and rows[2].mine:IsShown()
        and rows[3].score:GetText() == "X/6", "wowdle: today in the guild, best first")
    STUB.Script(rows[1], "OnEnter")
    check(#GameTooltip.lines == 3 and GameTooltip.lines[2]:find("WHITE8X8", 1, true), "wowdle: hover shows their squares")
    -- stats and share
    local st = W:Stats()
    check(st.played >= 1 and st.wins >= 1 and st.streak == 1 and st.dist[3] >= 1, "wowdle: stats")
    local share = W:ShareText()
    check(share:find("Wowdle #" .. W:Number(W:Current().day) .. "  3/6", 1, true) and select(2, share:gsub("\n", "")) == 3,
        "wowdle: copy result with squares")
    local opened
    local realOpen = ChatFrame_OpenChat
    ChatFrame_OpenChat = function(text) opened = text end
    STUB.Script(W.side.post, "OnClick")
    ChatFrame_OpenChat = realOpen
    check(opened == "/g Wowdle #" .. W:Number(W:Current().day) .. "  3/6", "wowdle: Post to guild puts the score in the chat box, no squares")
    -- a new day, a new word; a streak builds
    STUB.now = STUB.now + 86400
    check(#W:Current().guesses == 0 and W:State() == "playing", "wowdle: fresh board the next day")
    for _ = 1, 6 do W:Guess(W:Word(W:Current().day) == "ZZZZZ" and "QQQQQ" or "ZZZZZ") end
    W:Refresh()
    check(W:State() == "lost" and W.status:GetText():find(W:Word(W:Current().day), 1, true), "wowdle: a miss shows the word")
    check(W:Stats().streak == 0, "wowdle: a miss ends the streak")
    local h = ns.db.games.wowdle.history
    h[W:Day() + 1], h[W:Day() + 2] = 2, 4
    STUB.now = STUB.now + 2 * 86400
    check(W:Stats().streak == 2 and W:Stats().best >= 2, "wowdle: streak and best streak")
    STUB.now = STUB.now - 3 * 86400

    -- the longer word list starts on LIST2_DAY; earlier days keep the words people played
    check(#W:Word(W.LIST2_DAY - 1) == 5 and W:Word(W.LIST2_DAY - 1) == W.WORDS[((W.LIST2_DAY - 1) * 53) % #W.WORDS + 1],
        "wowdle: days before the change keep the old word")
    local lens, plurals = {}, {}
    local names = { IGNIS = true, ARGUS = true, ARTHAS = true, XAVIUS = true, DEFIAS = true, GILNEAS = true, TANARIS = true,
        FERALAS = true, RAGNAROS = true, SYLVANAS = true, SILITHUS = true, SUCCUBUS = true }
    for _, word in ipairs(W.WORDS2) do
        lens[#word] = (lens[#word] or 0) + 1
        if word:sub(-1) == "S" and not names[word] then plurals[#plurals + 1] = word end
        if word:find("[^A-Z]") then plurals[#plurals + 1] = word end
    end
    check(lens[5] and lens[6] and lens[7] and lens[8] and not lens[4] and not lens[9], "wowdle: words are 5 to 8 letters")
    check(#plurals == 0, "wowdle: no plurals in the new list (" .. table.concat(plurals, ",") .. ")")
    check(#W.WORDS2 % 53 ~= 0, "wowdle: every word gets its turn (list size isn't a multiple of 53)")
    local seen, day0 = {}, W.LIST2_DAY
    for d = day0, day0 + #W.WORDS2 - 1 do seen[W:Word(d)] = true end
    check(ns.Count(seen) == #W.WORDS2, "wowdle: the new list cycles through every word before repeating")
    -- play a day with an eight-letter word
    local longDay
    for d = day0, day0 + 400 do if #W:Word(d) == 8 then longDay = d break end end
    local saveNow = STUB.now
    STUB.now = longDay * 86400 - 1790000000 + 3600
    Games:SetMode("wowdle")
    local word8 = W:Word(W:Current().day)
    check(#word8 == 8 and W:Length() == 8, "wowdle: an eight-letter day")
    W:Refresh()
    local gl, _, gw = STUB.rect(W.grid)
    local vl = STUB.rect(W.view)
    check(W.tiles[1][8]:IsShown() and gw <= 400 and near(gl - vl, 12 + (400 - gw) / 2), "wowdle: eight tiles fit, centred")
    check(W.status:GetText():find("8 letters", 1, true), "wowdle: the line under the keyboard says how long the word is")
    local _, st, _, sh = STUB.rect(W.status)
    local _, vt = STUB.rect(W.view)
    check(vt - st > 64, "wowdle: that line sits below the game tabs, not over them")
    W.input:SetText("abcdefghij")
    STUB.Script(W.input, "OnTextChanged", true)
    check(W.typed == "ABCDEFGH", "wowdle: typing stops at the word's length")
    check(W:Guess("ABCDE") == "Needs 8 letters", "wowdle: guesses must match the word's length")
    W.typed = word8
    W:Submit()
    local rec8 = ns.Sync:Store("wowdle")["Jake-Realm:" .. W:Current().day]
    check(W:State() == "won" and rec8 and rec8.pat == "gggggggg", "wowdle: eight-letter solve shared")
    STUB.now = saveNow
    W.layoutLen = nil
    Games:SetMode("wowdle")
    W.input:SetFocus()
    Games:SetMode("sweeper")
    check(not W.input.__focus, "wowdle: switching away gives the keyboard back")
    Games:SetMode("wowdle")
    W.input:SetFocus()
    STUB.Fire("PLAYER_REGEN_DISABLED")
    check(not W.input.__focus and W.view:IsShown(), "wowdle: combat starting gives the keyboard back (keys cast, not type)")
    STUB.Fire("PLAYER_REGEN_ENABLED")
    Editor:ShowTab("boards")
end

-- Crafting: professions, recipes, search, directory -------------------------------------
do
    local C = ns.Crafting
    local NAMES = { [16665] = "Arcanite Reaper", [20201] = "Arcanite Rod", [30000] = "Reaper Blade",
        [9999] = "Unlearned Thing", [18000] = "Dense Sharpening Stone" }
    local slots = { 1, nil, nil, nil, 2 }
    local info = { { "Blacksmithing", 1, 285, 300, 0, 0, 164 }, { "Cooking", 2, 150, 225, 0, 0, 185 } }
    GetProfessions = function() return slots[1], slots[2], slots[3], slots[4], slots[5] end
    GetProfessionInfo = function(i) return unpack(info[i]) end
    C_Spell = { GetSpellName = function(id) return NAMES[id] end }
    local linked = false
    local known = { 16665, 9999, 20201 }
    C_TradeSkillUI = {
        IsTradeSkillLinked = function() return linked end,
        IsTradeSkillGuild = function() return false end,
        IsNPCCrafting = function() return false end,
        IsTradeSkillReady = function() return true end,
        GetBaseProfessionInfo = function() return { professionName = "Blacksmithing", skillLevel = 285 } end,
        GetAllRecipeIDs = function() return known end,
        GetRecipeInfo = function(id) return NAMES[id] and { name = NAMES[id], learned = id ~= 9999 } end,
    }

    check(C.Unpack(C.Pack({ 1, 64, 16665, 2 ^ 24 - 1 }))[4] == 2 ^ 24 - 1 and #C.Pack({ 1, 2 }) == 8, "crafting: recipe IDs pack four digits each")
    check(C.ReadProfessions and #C:ReadProfessions() == 2 and C:ReadProfessions()[1].name == "Blacksmithing", "crafting: reads the profession slots")

    STUB.Fire("TRADE_SKILL_SHOW")
    STUB.Advance(3)
    local rec = ns.Sync:Store("recipes")["Jake-Realm:Blacksmithing"]
    check(rec and rec.ids == C.Pack({ 16665, 20201 }), "crafting: own learned recipes shared when the window opens")
    local profs = ns.Sync:Store("profs")["Jake-Realm"]
    check(profs and profs.list == "Blacksmithing:285:300|Cooking:150:225", "crafting: professions and skill shared")

    -- someone else's linked list is never taken as ours
    linked = true
    known = { 16665, 20201, 30000 }
    STUB.Fire("TRADE_SKILL_LIST_UPDATE")
    STUB.Advance(3)
    check(ns.Sync:Store("recipes")["Jake-Realm:Blacksmithing"].ids == C.Pack({ 16665, 20201 }), "crafting: a linked profession isn't read")
    linked = false

    -- a guildie's records arrive through sync
    local now = ns.Now()
    ns.Sync:Apply(ns.Sync.collections.profs, { id = "Raider03-Realm", rev = now, by = "Raider03-Realm", author = "Raider03-Realm",
        t = now, list = "Blacksmithing:300:300|Mining:300:300" })
    ns.Sync:Apply(ns.Sync.collections.recipes, { id = "Raider03-Realm:Blacksmithing", rev = now, by = "Raider03-Realm",
        author = "Raider03-Realm", t = now, prof = "Blacksmithing", ids = C.Pack({ 16665, 30000, 18000 }) })
    check(not ns.Sync:Apply(ns.Sync.collections.recipes, { id = "Raider04-Realm:Blacksmithing", rev = now, by = "Raider05-Realm",
        author = "Raider04-Realm", t = now, prof = "Blacksmithing", ids = C.Pack({ 1 }) }), "crafting: nobody shares recipes for someone else")
    check(not ns.Sync:Apply(ns.Sync.collections.recipes, { id = "Raider04-Realm:Blacksmithing", rev = now, by = "Raider04-Realm",
        author = "Raider04-Realm", t = now, prof = "Blacksmithing", ids = "ABC" }), "crafting: malformed recipe lists rejected")

    -- Raider03 is online; count ourselves offline so the ordering is tested
    local meOnline = ns.Roster.online["Jake-Realm"]
    ns.Roster.online["Jake-Realm"] = nil
    local hits = C:Search("arcanite")
    check(#hits == 2 and hits[1].name == "Arcanite Reaper" and #hits[1].crafters == 2, "crafting: search finds a recipe and its crafters")
    check(hits[1].crafters[1].name == "Raider03-Realm", "crafting: online crafters listed first")
    hits = C:Search("reaper")
    check(#hits == 2 and hits[1].name == "Reaper Blade" and hits[2].name == "Arcanite Reaper", "crafting: names starting with the search come first")
    check(#C:Search("  ") == 0 and #C:Search("nothing like this") == 0, "crafting: empty and unmatched searches")
    local dir = C:Directory()
    check(#dir.Blacksmithing == 2 and dir.Blacksmithing[1].name == "Raider03-Realm" and dir.Blacksmithing[1].recipes == 3,
        "crafting: directory lists members, online first, with recipe counts")
    check(dir.Mining and #dir.Mining == 1 and dir.Cooking and #dir.Cooking == 1, "crafting: every profession has its members")

    -- the page
    SlashCmdList.POGRAID("crafting")
    local left, right = C.left, C.right
    check(C.page and C.page:IsShown() and left.rows[1].name:GetText() == "Blacksmithing", "crafting: tab opens with the professions list")
    check(right.status:GetText() == "open your cooking window once to share recipes!",
        "crafting: a nudge to share the other profession")
    STUB.Script(left.rows[1], "OnClick")
    check(C.selected == "Blacksmithing" and right.rows[1]:IsShown() and right.rows[1].name:GetText() == "Raider03"
        and right.rows[1].right:GetText():find("300 / 300", 1, true) ~= nil, "crafting: picking a profession shows its members")
    -- a member's recipe book: click, scroll, filter, back
    local raider = right.rows[1]
    STUB.Script(raider, "OnClick", "RightButton")
    check(C.member == nil, "crafting: right-clicking a member doesn't open their recipes")
    STUB.Script(raider, "OnClick", "LeftButton")
    check(C.member == "Raider03-Realm" and right.back:IsShown() and right.count == nil
        and right.rows[1].name:GetText() == "Arcanite Reaper" and right.rows[2].name:GetText() == "Dense Sharpening Stone"
        and right.rows[3].name:GetText() == "Reaper Blade" and not right.rows[4]:IsShown(), "crafting: clicking a member lists all their recipes")
    check(right.title:GetText():find("Raider03", 1, true) ~= nil and C.searchBox.placeholder:GetText() == "Search Raider03's Blacksmithing recipes",
        "crafting: title and search box say whose recipes these are")
    C.searchBox:SetText("reaper")
    STUB.Script(C.searchBox, "OnTextChanged")
    check(C.member and right.rows[1].name:GetText() == "Arcanite Reaper" and not right.rows[3]:IsShown()
        and right.rows[2].name:GetText() == "Reaper Blade", "crafting: search filters the member's recipes")
    STUB.Script(right.back, "OnClick")
    check(C.member == nil and not right.back:IsShown() and right.rows[1].kind == "member" and C.searchBox:GetText() == "",
        "crafting: Back returns to the members")
    STUB.Script(left.rows[1], "OnClick") -- Blacksmithing off
    for _, row in ipairs(left.rows) do
        if row.item == "Cooking" then
            check(row.icon.__texture == "Interface\\Icons\\INV_Misc_Food_15", "crafting: Cooking has its icon")
            STUB.Script(row, "OnClick")
        end
    end
    STUB.Script(right.rows[1], "OnClick", "LeftButton")
    check(C.member == "Jake-Realm" and right.empty:IsShown() and right.empty:GetText():find("hasn't shared their Cooking recipes", 1, true) ~= nil,
        "crafting: a member who hasn't shared gets a clear note")
    STUB.Script(left.rows[1], "OnClick")
    check(C.member == nil and C.selected == "Blacksmithing", "crafting: picking a profession leaves the recipe book")
    slots = { 1, nil, nil, 3, 2 }
    info[3] = { "Fishing", 3, 75, 150, 0, 0, 356 }
    check(not C:StatusText():lower():find("fishing", 1, true), "crafting: no nudge to open a Fishing window")
    slots = { 1, nil, nil, nil, 2 }

    C.searchBox:SetText("arcanite")
    STUB.Script(C.searchBox, "OnTextChanged")
    check(right.rows[1].kind == "recipe" and right.rows[1].name:GetText() == "Arcanite Reaper" and right.rows[2].name:GetText() == "Arcanite Rod"
        and not right.rows[3]:IsShown(), "crafting: typing shows matching recipes")
    check(right.rows[1].right:GetText() == "Raider03, Jake", "crafting: recipe rows name the crafters, online first, no counts")
    check(left.rows[1].right == nil, "crafting: profession tiles don't count crafters")
    -- tiles: two to a row, the profession's icon on each
    local l1, t1_, w1 = STUB.rect(left.rows[1])
    local l2, t2_ = STUB.rect(left.rows[2])
    local l3, t3_ = STUB.rect(left.rows[3])
    local cl = STUB.rect(left)
    check(left.rows[1].icon.__texture == 136241 and near(l1, cl + 12) and near(l2, l1 + w1 + 8) and near(t2_, t1_)
        and near(l3, l1) and near(t1_ - t3_, 92 + 8), "crafting: professions as icon tiles, two to a row")
    STUB.Script(right.rows[1], "OnEnter")
    local tip = table.concat(GameTooltip.lines, "\n")
    check(tip:find("Raider03", 1, true) and tip:find("Blacksmithing", 1, true), "crafting: hover lists crafters and professions")
    C.searchBox:SetText("")
    STUB.Script(C.searchBox, "OnTextChanged")

    -- dropping a profession withdraws its recipes
    slots = { 2 }
    info[2] = { "Cooking", 2, 150, 225, 0, 0, 185 }
    C:PublishProfessions()
    check(ns.Sync:Store("recipes")["Jake-Realm:Blacksmithing"].deleted and ns.Sync:Store("profs")["Jake-Realm"].list == "Cooking:150:225",
        "crafting: a dropped profession's recipes are withdrawn")
    check(#C:Search("arcanite rod") == 0, "crafting: and no longer found")
    -- no professions at all: shared as an empty list, which everyone accepts
    slots = {}
    C:PublishProfessions()
    local empty = ns.Sync:Store("profs")["Jake-Realm"]
    check(empty.list == nil and ns.Sync.collections.profs.valid(empty), "crafting: no professions shares an empty list others accept")
    -- a client that can't read professions never wipes what was shared
    ns.Roster.online["Jake-Realm"] = meOnline
    GetProfessions, GetProfessionInfo, C_TradeSkillUI, C_Spell = nil, nil, nil, nil
    ns.Sync:Write("profs", { id = "Jake-Realm", author = "Jake-Realm", t = ns.Now(), list = "Cooking:150:225" })
    C:PublishProfessions()
    check(ns.Sync:Store("profs")["Jake-Realm"].list == "Cooking:150:225", "crafting: unreadable professions leave the shared list alone")
    -- the classic skill list: a collapsed Professions header shows no rows under it, which
    -- mustn't wipe what was shared (0.16.2)
    local skills = { { skillName = "Professions", isHeader = true }, { skillName = "Secondary Skills", isHeader = true } }
    local realSkill = C_SkillInfo
    C_SkillInfo = { GetNumSkillLines = function() return #skills end, GetSkillLineInfo = function(i) return skills[i] end }
    local _, readable, from = C:ReadProfessions()
    C:PublishProfessions()
    check(readable and from == "skills" and ns.Sync:Store("profs")["Jake-Realm"].list == "Cooking:150:225",
        "crafting: a collapsed Professions header in the skill list leaves the shared list alone")
    table.insert(skills, 2, { skillName = "Alchemy", skillRank = 120, skillMaxRank = 150 })
    C:PublishProfessions()
    check(ns.Sync:Store("profs")["Jake-Realm"].list == "Alchemy:120:150", "crafting: and the skill list is read when it shows them")
    C_SkillInfo = realSkill
    ns.Editor:ShowTab("home")
end

-- Profiles: accounts, Most played with, kudos, professions, page ---------------------------
do
    local P, Sync, UI = ns.Profiles, ns.Sync, ns.UI
    local Editor = ns.Editor
    STUB.party, STUB.roster, STUB.instance = nil, nil, { "Stormwind", "none" }
    table.insert(STUB.guild, { name = "Jakealt-Realm", rankIndex = 2, level = 23, online = false, class = "MAGE" })
    ns.Roster:ScanGuild()
    local me = Sync:Me()
    local guild = Sync:GuildName()
    local syncKey = ns.GuildKey() -- (sync stores are per guild and realm since 0.16.1)
    local now = ns.Now()
    local function apply(name, rec) return Sync:Apply(Sync.collections[name], rec) end
    local function prof(who, t)
        local r = { id = who, rev = now, by = who, author = who, t = now }
        for k, v in pairs(t or {}) do r[k] = v end
        return r
    end

    -- a test build of 0.13 kept Most played with per character, a profile per
    -- character and a wall: all of it moves to the account
    ns.db.account = nil
    ns.db.profiles = { guid1 = { together = { ["Raider05-Realm"] = 300 }, pins = { "Raider07-Realm" }, hidden = { x = true } },
        guid2 = { together = { ["Raider05-Realm"] = 200 }, pins = {}, hidden = {} } }
    ns.db.selfNames = ns.db.selfNames or {}
    ns.db.selfNames.testguid = me
    ns.db.sync[syncKey].wall = { old = { id = "old" } }
    ns.db.sync[syncKey].profile[me] = prof(me, { status = "From the test build", icon = 134169 })
    local a = P:Mine()
    check(a.together["Raider05-Realm"] == 500 and ns.db.profiles == nil and a.pins == nil,
        "accounts: the test build's Most played with moves to the account")
    check(a.content.status == "From the test build" and a.content.icon == 134169 and ns.db.sync[syncKey].wall == nil,
        "accounts: and its profile, and the old wall is dropped")
    wipe(a.together); wipe(a.content); a.ed = nil
    ns.db.sync[syncKey].profile[me] = nil
    ns.db.selfNames.testguid = nil

    -- our profile
    P:Save({ status = "Farming Devilsaur", about = "Hunter, raider, menace." })
    local mine = P:Get(me)
    check(a.content.status == "Farming Devilsaur" and mine and mine.status == "Farming Devilsaur"
        and mine.about == "Hunter, raider, menace." and mine.ed == a.ed and mine.chars == nil,
        "accounts: saving keeps the profile on the account and shares it")
    P:Save({ status = false, fav1 = "Molten Core" })
    mine = P:Get(me)
    check(mine.status == nil and mine.about == "Hunter, raider, menace." and mine.fav1 == "Molten Core",
        "accounts: fields change one at a time, false clears")
    local _, back = Sync:DecodeRecord(Sync:EncodeRecord(Sync.collections.profile, mine))
    check(back and back.about == mine.about and back.fav1 == "Molten Core" and back.ed == mine.ed, "accounts: a profile survives the wire")

    -- only you write your record; junk is refused
    check(not apply("profile", prof("Raider03-Realm", { by = "Raider05-Realm", status = "hacked" })), "accounts: nobody writes someone else's record")
    check(not apply("profile", prof("Raider03-Realm", { id = "Raider04-Realm" })), "accounts: a record's id is its character")
    check(not apply("profile", prof("Raider03-Realm", { status = ("x"):rep(61) }))
        and not apply("profile", prof("Raider03-Realm", { nick = ("x"):rep(21) })), "accounts: over-long text refused")
    check(not apply("profile", prof("Raider03-Realm", { icon = 0 })) and not apply("profile", prof("Raider03-Realm", { icon = 2.5 }))
        and not apply("profile", prof("Raider03-Realm", { ed = -1 })), "accounts: bad numbers refused")

    -- our characters: every one we play joins the account
    a.chars[guild]["Jakealt-Realm"] = now - 100
    P:Publish()
    check(P:Get(me).chars == "Jake-Realm,Jakealt-Realm" and P:IsMine("Jakealt-Realm") and #P:Linked(me) == 2,
        "accounts: our characters are listed on our record")
    check(P:Content("Jakealt-Realm") == a.content and P:Main("Jakealt-Realm") == me, "accounts: our alt shows our profile")

    -- someone else's account: linked only when both records list each other
    now = now + 10
    apply("profile", prof("Raider03-Realm", { status = "Old news", chars = "Raider03-Realm,Raider09-Realm", ed = 100 }))
    apply("profile", prof("Raider09-Realm", { rev = now + 1, status = "Looking for Scholo", chars = "Raider03-Realm,Raider09-Realm", ed = 200,
        icon = 135349, color = 3, song = 2, role = "H", top = "Raider05-Realm,Raider06-Realm" }))
    apply("profile", prof("Raider05-Realm", { status = "I'm Raider03 now", chars = "Raider03-Realm,Raider05-Realm", ed = 900 }))
    local l3 = P:Linked("Raider03-Realm")
    check(#l3 == 2 and l3[2] == "Raider09-Realm" and #P:Linked("Raider05-Realm") == 1,
        "accounts: two records that list each other are one account; a one-sided claim isn't")
    -- a character last shared before its account knew about the other one
    -- (no list yet): linked when the other lists it and the profile edit matches
    apply("profile", prof("Raider16-Realm", { status = "I tank", chars = "Raider16-Realm,Raider17-Realm", ed = 5000 }))
    apply("profile", prof("Raider17-Realm", { status = "I tank", ed = 5000 }))
    local l16, l17 = P:Linked("Raider16-Realm"), P:Linked("Raider17-Realm")
    check(#l16 == 2 and #l17 == 2 and l17[2] == "Raider16-Realm",
        "accounts: an older record with no list yet joins when the profile edit matches, from either side")
    apply("profile", prof("Raider18-Realm", { status = "Totally Raider19", chars = "Raider18-Realm,Raider19-Realm", ed = 6000 }))
    apply("profile", prof("Raider19-Realm", { status = "Me", ed = 7000 }))
    check(#P:Linked("Raider19-Realm") == 1 and #P:Linked("Raider18-Realm") == 1,
        "accounts: but not when the profiles differ (nobody can claim someone else's character)")
    apply("profile", prof("Raider21-Realm", { status = "I tank", chars = "Raider16-Realm,Raider21-Realm", ed = 5000 }))
    check(#P:Linked("Raider21-Realm") == 1 and #P:Linked("Raider16-Realm") == 2,
        "accounts: copying a profile can't claim a character whose record lists its own characters")
    check(P:Content("Raider03-Realm").status == "Looking for Scholo" and P:Content("Raider09-Realm").status == "Looking for Scholo",
        "accounts: the newest edit shows on every character")
    check(P:Portrait("Raider03-Realm") == 135349 and P:Portrait("Raider04-Realm") == 135428,
        "accounts: their portrait, or their class icon until they pick one")
    local r3, g3, b3 = P:Color("Raider03-Realm")
    check(r3 == P.COLORS[3][1] and g3 == P.COLORS[3][2] and b3 == P.COLORS[3][3] and P:Song("Raider03-Realm")[2] == "Stormwind",
        "accounts: theme color and song")
    check(P:Main("Raider09-Realm") == "Raider03-Realm", "accounts: the account goes by its highest level character")
    local top3 = P:Top("Raider03-Realm")
    check(#top3 == 2 and top3[1] == "Raider05-Realm", "accounts: their Most played with, as their account shared it")

    -- Most played with: time grouped per account, counted every minute
    STUB.party = { { name = "Raider05-Realm", class = "HUNTER" }, { name = "Raider06-Realm", class = "DRUID" },
        { name = "Pugsley", class = "ROGUE" }, { name = "Jakealt-Realm", class = "MAGE" } }
    -- (the stub's clock jumps, so a minute at a time to let every tick run)
    local function minutes(n) for _ = 1, n do STUB.Advance(60) end end
    minutes(20)
    STUB.party = { { name = "Raider05-Realm", class = "HUNTER" } }
    minutes(10)
    STUB.party = nil
    STUB.roster = { { name = "Jake" }, { name = "Raider07-Realm", online = false }, { name = "Raider08-Realm" } }
    minutes(15)
    STUB.roster = nil
    check(a.together["Raider05-Realm"] == 1800 and a.together["Raider06-Realm"] == 1200 and a.together["Raider08-Realm"] == 900,
        "most played: time grouped counted per guild member, party and raid")
    check(a.together.Pugsley == nil and a.together["Raider07-Realm"] == nil and a.together["Jakealt-Realm"] == nil
        and a.together[me] == nil, "most played: pugs, offline raid members and our own characters don't count")
    local function top() return table.concat(P:TopNames(), ",") end
    check(top() == "Raider05-Realm,Raider06-Realm,Raider08-Realm", "most played: most time grouped first")
    a.together["Raider09-Realm"], a.together["Raider03-Realm"] = 500, 500
    check(top() == "Raider05-Realm,Raider06-Realm,Raider03-Realm,Raider08-Realm",
        "most played: someone's characters add up, shown as their account")
    a.together["Raider10-Realm"] = 300
    check(not top():find("Raider10", 1, true), "most played: a few minutes together isn't enough")
    P:Publish()
    check(P:Get(me).top == top(), "most played: shared")
    for i = 11, 15 do a.together[("Raider%02d-Realm"):format(i)] = 700 + i end
    check(#P:TopNames() == 5 and top() == "Raider05-Realm,Raider06-Realm,Raider03-Realm,Raider08-Realm,Raider15-Realm",
        "most played: the top five")
    for i = 11, 15 do a.together[("Raider%02d-Realm"):format(i)] = nil end
    P:Publish()

    -- kudos
    local week = P.Week()
    local T = 2900 * 604800 + 5 * 86400 + 15 * 3600
    check(os.date("!%A %H:%M", T) == "Tuesday 15:00" and P.Week(T) == P.Week(T - 1) + 1 and P.Week(T + 604799) == P.Week(T),
        "kudos: weeks turn over at the Tuesday reset")
    check(P:GiveKudos("Raider03-Realm", 1) == nil and P:GiveKudos("Raider03-Realm", 1, "   ") == nil,
        "kudos: not without a message")
    check(P:GiveKudos("Raider03-Realm", 1, "Thanks for the |cffff0000heals|r") == true, "kudos: giving one")
    local kid = me .. ":1:Raider03-Realm"
    local k1 = Sync:Store("kudos")[kid]
    check(k1 and k1.n == 1 and k1.wk == week and k1.to == "Raider03-Realm" and k1.msg == "Thanks for the /cffff0000heals/r",
        "kudos: shared as a count per giver, kind and person, with the message")
    local kinds, recent, total, givers = P:Kudos("Raider03-Realm")
    check(kinds[1].n == 1 and kinds[1].gave and total == 1 and givers == 1 and recent[1].id == kid, "kudos: counted")
    check(P:GiveKudos("Raider03-Realm", 1) == false and Sync:Store("kudos")[kid].n == 0 and P:Kudos("Raider03-Realm")[1].n == 0,
        "kudos: clicking again the same week takes it back")
    check(P:GiveKudos("Raider03-Realm", 1, "For real") == true and Sync:Store("kudos")[kid].n == 1
        and Sync:Store("kudos")[kid].msg == "For real", "kudos: and gives it again, the newest message kept")
    -- kudos to their alt count on their account; their own alts' don't
    check(apply("kudos", { id = "Raider05-Realm:2:Raider09-Realm", rev = now, by = "Raider05-Realm", author = "Raider05-Realm", t = now,
        to = "Raider09-Realm", kind = 2, n = 3, wk = week - 2, msg = "Never died once" }), "kudos: a guildie's kudos arrive")
    apply("kudos", { id = "Raider09-Realm:3:Raider03-Realm", rev = now, by = "Raider09-Realm", author = "Raider09-Realm", t = now,
        to = "Raider03-Realm", kind = 3, n = 5, wk = week, msg = "me me me" })
    apply("kudos", { id = "Raider06-Realm:8:Raider03-Realm", rev = now, by = "Raider06-Realm", author = "Raider06-Realm", t = now,
        to = "Raider03-Realm", kind = 8, n = 2, wk = week, msg = "lol" })
    kinds, recent, total, givers = P:Kudos("Raider03-Realm")
    check(kinds[2].n == 3 and kinds[3].n == 0 and total == 4 and givers == 2,
        "kudos: an account's characters share their kudos, can't give themselves any, and Funny is retired")
    check(P:GiveKudos("Raider03-Realm", 8, "lol") == nil and P.KUDOS[9][2] == "GGWP", "kudos: Funny can't be given, GGWP can")
    check(P:GiveKudos("Jakealt-Realm", 1, "hi") == nil and P:GiveKudos(me, 1, "hi") == nil, "kudos: none for our own characters")
    local function bad(t)
        local r = { id = "Raider05-Realm:1:Raider06-Realm", rev = now, by = "Raider05-Realm", author = "Raider05-Realm", t = now,
            to = "Raider06-Realm", kind = 1, n = 1, wk = week, msg = "nice" }
        for k, v in pairs(t) do r[k] = v end
        return not apply("kudos", r)
    end
    check(bad({ by = "Raider07-Realm" }) and bad({ id = "Raider05-Realm:2:Raider06-Realm" }) and bad({ kind = 0 })
        and bad({ n = 521 }) and bad({ to = "Raider05-Realm", id = "Raider05-Realm:1:Raider05-Realm" }),
        "kudos: someone else's, mismatched, unknown or self kudos refused")
    check(bad({ msg = false }) and bad({ msg = ("x"):rep(81) }) and not bad({}), "kudos: a message is required, and short")
    -- one a week per kind, from the whole account
    apply("kudos", { id = "Jakealt-Realm:4:Raider05-Realm", rev = now, by = "Jakealt-Realm", author = "Jakealt-Realm", t = now,
        to = "Raider05-Realm", kind = 4, n = 1, wk = week, msg = "from my alt" })
    STUB.printed = {}
    check(P:GiveKudos("Raider05-Realm", 4, "again") == nil and printedContains("you gave that from Jakealt this week"),
        "kudos: one a week per kind, from any of our characters")
    STUB.Advance(7 * 86400)
    check(P:GiveKudos("Raider03-Realm", 1, "Week two") == true and Sync:Store("kudos")[kid].n == 2
        and P:Kudos("Raider03-Realm")[1].n == 2, "kudos: next week it counts up")

    -- professions: the two main ones
    apply("profs", { id = "Raider10-Realm", rev = now, by = "Raider10-Realm", author = "Raider10-Realm", t = now,
        list = "Cooking:300:300|Alchemy:250:300|Herbalism:300:300|Fishing:150:300" })
    local pr = P:Professions("Raider10-Realm")
    check(#pr == 2 and pr[1].name == "Alchemy" and pr[1].icon == 136240 and pr[1].recipes == nil and pr[2].name == "Herbalism"
        and pr[2].gathering, "professions: main professions only, gathering ones marked")
    local p3 = P:Professions("Raider03-Realm")
    check(#p3 == 2 and p3[1].name == "Blacksmithing" and p3[1].recipes == 3 and p3[1].rank == 300 and not p3[2].gathering,
        "professions: skill and shared recipe count")

    -- the page
    STUB.music = nil
    SlashCmdList.POGRAID("profile Raider03")
    check(Editor.currentTab == "profiles" and P.page:IsShown() and P.viewing == "Raider03-Realm", "page: /pog profile <name> opens theirs")
    local b = P.banner
    check(b.name:GetText():find("Raider03", 1, true) and b.status:GetText() == "Looking for Scholo"
        and b.info:GetText():find("Level 60 Mage", 1, true) and b.info:GetText():find("Heals", 1, true), "page: banner")
    check(b.whisper:IsShown() and not b.edit:IsShown() and b.song:GetText() == "Song: Stormwind", "page: someone else's buttons and song")
    check(STUB.music == 53211 and b.play.label:GetText() == "Stop", "page: their song plays")
    STUB.Script(b.play, "OnClick")
    check(STUB.music == nil and b.play.label:GetText() == "Play", "page: and stops")
    P:Refresh()
    check(STUB.music == nil, "page: refreshing doesn't start it again")
    check(P.aboutCard.infoRows[1].value:GetText() == "Raider09" and P.aboutCard.text:GetText() == "Nothing here yet.",
        "page: their other characters")
    -- one page per account: opening an alt shows it, on the alt's professions
    P:Open("Raider09-Realm")
    check(P.viewing == "Raider03-Realm" and P.profChar == "Raider09-Realm" and P.profCard.switch:IsShown()
        and P.profCard.switch.label:GetText() == "Raider09" and not P.profCard.tiles[1]:IsShown(),
        "accounts: opening an alt shows the account's page, on the alt's professions")
    local pmenu
    local realShowP = UI.ShowMenu
    UI.ShowMenu = function(_, e) pmenu = e end
    STUB.Script(P.profCard.switch, "OnClick")
    UI.ShowMenu = realShowP
    check(pmenu[2].text == "   Raider03" and pmenu[3].text == "> Raider09", "accounts: the professions card can switch character")
    pmenu[2].func()
    check(P.profChar == "Raider03-Realm" and P.profCard.tiles[1].name:GetText() == "Blacksmithing", "accounts: switched")
    local tiles = P.topCard.tiles
    check(tiles[1].member == "Raider05-Realm" and tiles[2]:IsShown() and not tiles[3]:IsShown(), "page: their Most played with")
    -- members: one row per account
    local rows, r03, r09 = P.list.rows, nil, nil
    for _, row in ipairs(rows) do
        if row.member == "Raider03-Realm" then r03 = row end
        if row.member == "Raider09-Realm" then r09 = row end
    end
    check(r03 and not r09 and not r03.name:GetText():find("+1", 1, true) and r03.sel:IsShown(), "list: one row per account (no +1 since 0.16)")
    local listed = {}
    for _, m in ipairs(P:Members()) do listed[m] = true end
    check(listed["Raider03-Realm"] and listed[me] and not listed["Raider20-Realm"] and not P:HasAddon("Raider20-Realm"),
        "list: only people confirmed to have Pog Raid")
    ns.db.versions = ns.db.versions or {}
    ns.db.versions["Raider21-Realm"] = { v = "0.13.0", t = ns.Now() }
    check(P:HasAddon("Raider21-Realm"), "list: someone we've heard the version check from counts")
    ns.db.versions["Raider21-Realm"] = nil
    P.searchBox:SetText("raider20")
    STUB.Script(P.searchBox, "OnTextChanged")
    check(not rows[1]:IsShown() and P.list.empty:GetText() == "Nobody with Pog Guild Tools matches.", "list: searching someone without it")
    -- scrolling the list doesn't work out who owns which alt over and over (Jake: "frame drops when scrolling the profile page")
    do
        local search = P.search
        P.search = ""
        -- (how often the whole guild's profiles are read through to see who owns which alt)
        local realClaims, built = P.Claims, 0
        P.Claims = function(self, ...)
            local kept = self.claims
            local map = realClaims(self, ...)
            if self.claims ~= kept then built = built + 1 end
            return map
        end
        STUB.Script(P.list, "OnMouseWheel", -1)
        local wheel = built
        built = 0
        P:Refresh()
        local whole = built
        built = 0
        P:RefreshCharacter()
        P:RefreshKudos()
        P:RefreshBanner()
        local cards = built
        P.Claims = realClaims
        check(P.memo == nil and wheel <= 1 and whole <= 1 and cards <= 1, "list: a notch of the wheel reads the guild's profiles through once, not once a name ("
            .. wheel .. ", whole page " .. whole .. ", three cards " .. cards .. ")")
        -- and a redraw that goes wrong doesn't leave its memo behind
        local realMembers = P.Members
        P.Members = function() error("broken") end
        local ok = pcall(P.RefreshList, P)
        P.Members = realMembers
        check(not ok and P.memo == nil, "list: (a redraw that fails leaves no memo behind)")
        P.search = search
        P:Refresh()
    end
    STUB.printed = {}
    P:Open("Raider20-Realm")
    check(P.viewing == "Raider03-Realm" and printedContains("doesn't have Pog Guild Tools yet"), "page: no profile without Pog Raid")
    P.searchBox:SetText("raider09")
    STUB.Script(P.searchBox, "OnTextChanged")
    check(rows[1].member == "Raider03-Realm" and not rows[2]:IsShown(), "list: searching an alt finds the account")
    P.searchBox:SetText("")
    STUB.Script(P.searchBox, "OnTextChanged")
    -- 0.16: online first, then profiles someone has set up, then the rest, each alphabetical
    local members, online = P:Members()
    local sorted, prev, sawOnline, sawCustom = true, nil, false, false
    for _, m in ipairs(members) do
        local key = { online[m] and 0 or 1, P:Customized(m) and 0 or 1, P:Name(m):lower() }
        if online[m] then sawOnline = true end
        if P:Customized(m) then sawCustom = true end
        if prev and (key[1] < prev[1] or (key[1] == prev[1] and (key[2] < prev[2] or (key[2] == prev[2] and key[3] < prev[3])))) then
            sorted = false
        end
        prev = key
    end
    check(#members > 1 and sawOnline and sawCustom and sorted,
        "list: online first, then set-up profiles, then everyone else, each alphabetical")
    STUB.Script(tiles[1], "OnClick")
    check(P.viewing == "Raider05-Realm", "page: clicking someone in Most played with opens their profile")
    P:Open("Raider03-Realm")

    -- professions and the recipe book
    local pt = P.profCard.tiles
    -- 0.16: no recipe count on the tile; the hint says whether there's a book to browse
    check(pt[1].name:GetText() == "Blacksmithing" and pt[1].skill:GetText() == "300 / 300" and pt[1].recipes == nil
        and pt[1].hint:GetText() == "Browse recipes" and pt[2].hint:GetText() == "Recipes not shared yet", "page: profession tiles")
    STUB.Script(pt[1], "OnClick")
    local book = P.book
    check(book:IsShown() and not P.aboutCard:IsShown() and book.rows[1].recipe and book.rows[1].recipe.name == "Arcanite Reaper"
        and book.rows[3]:IsShown() and not book.rows[4]:IsShown() and book.meta:GetText() == "300 / 300",
        "book: clicking a profession opens their recipes")
    book.search:SetText("reaper")
    STUB.Script(book.search, "OnTextChanged")
    check(book.rows[2]:IsShown() and not book.rows[3]:IsShown(), "book: search")
    STUB.Script(book.back, "OnClick")
    check(not book:IsShown() and P.aboutCard:IsShown(), "book: Back")
    STUB.Script(pt[2], "OnClick")
    check(book:IsShown() and book.empty:IsShown() and book.empty:GetText():find("hasn't shared their Mining", 1, true),
        "book: a profession whose recipes aren't shared says so")
    P:CloseBook()
    P:Open("Raider10-Realm")
    STUB.Script(P.profCard.tiles[2], "OnClick")
    check(not book:IsShown() and P.profCard.tiles[2].hint:GetText() == "", "book: gathering professions have no book")
    P:Open("Raider03-Realm")

    -- kudos: the latest ones, no counts
    local kcard = P.kudosCard
    check(kcard.rows[1]:IsShown() and kcard.rows[2]:IsShown() and not kcard.rows[3]:IsShown() and kcard.meta:GetText() == ""
        and kcard.give:IsShown(), "page: their latest kudos, and no counts")
    local heads = kcard.rows[1].head:GetText() .. "|" .. kcard.rows[2].head:GetText()
    check(heads:find("Clutch heals", 1, true) and heads:find("Great tank", 1, true) and not heads:find("Funny", 1, true)
        and kcard.rows[1].msg:GetText() == "Week two" and kcard.rows[1].icon.__texture == P.KUDOS[1][1],
        "page: each with its kind, giver and message, newest first")
    STUB.Script(kcard.rows[1], "OnEnter")
    local ktip = table.concat(GameTooltip.lines, "|")
    check(ktip:find("Clutch heals", 1, true) and ktip:find("from Jake", 1, true) and ktip:find("Week two", 1, true),
        "page: hovering a kudos shows it in full")
    -- giving: a menu of the kinds, then a few words
    local kmenu
    local realShowK = UI.ShowMenu
    UI.ShowMenu = function(_, e) kmenu = e end
    STUB.Script(kcard.give, "OnClick")
    local ktexts = {}
    for _, e in ipairs(kmenu) do ktexts[#ktexts + 1] = e.text end
    ktexts = table.concat(ktexts, "|")
    check(#kmenu == 9 and kmenu[9].text:find("GGWP", 1, true) and kmenu[2].text:find("take back", 1, true)
        and not ktexts:find("Funny", 1, true), "page: Give kudos lists the kinds, GGWP instead of Funny, ours this week marked")
    kmenu[6].func()
    local kc = UI.composeFrame
    check(kc:IsShown() and kc.heading:GetText() == "Helpful for Raider03", "page: picking one asks for a few words")
    STUB.Script(kc.submit, "OnClick")
    check(kc:IsShown() and kcard.rows[1].msg:GetText() == "Week two", "page: not without them")
    kc.field2:SetText("Showed me the Gnomeregan route")
    STUB.Script(kc.submit, "OnClick")
    check(kcard.rows[1].msg:GetText() == "Showed me the Gnomeregan route" and kcard.rows[3]:IsShown(), "page: given, at the top")
    STUB.Script(kcard.give, "OnClick")
    check(kmenu[6].text:find("take back", 1, true), "page: then it can be taken back")
    kmenu[6].func()
    UI.ShowMenu = realShowK
    check(kcard.rows[1].msg:GetText() == "Week two" and not kcard.rows[3]:IsShown(), "page: taken back")

    -- layout
    local pl, pt0 = STUB.rect(P.page)
    local function edges(f)
        local l, t, w, h = STUB.rect(f)
        return l - pl, pt0 - t, l - pl + w, pt0 - t + h
    end
    local bl, btop, br, bb = edges(b)
    local al, at, ar = edges(P.aboutCard)
    local _, _, _, pb = edges(P.profCard)
    local cl_, ct_, cr_, cb_ = edges(P.charCard)
    local tl, tt, tr = edges(P.topCard)
    local _, _, kr, kb = edges(P.kudosCard)
    local ll, _, lr = edges(P.list)
    local ml, _, _, mb = edges(P.mine)
    local _, st = edges(P.searchBox)
    local _, kt = edges(P.kudosCard)
    local _, _, _, tb = edges(P.topCard)
    local _, pt_ = edges(P.profCard)
    local _, _, _, ab = edges(P.aboutCard)
    check(bl == al and al == lr + 12 and tl == al and tr == ar and br == cr_ and cr_ == kr and br == 902 - 12,
        "layout: columns line up left and right")
    check(btop == st and at == ct_ and pt_ == ab + 8 and tt == pb + 8 and kt == cb_ + 8 and tb == kb and kb == mb
        and mb == ns.PAGE_H - 12, "layout: tops and bottoms line up")
    check(math.abs((cl_ - ar) - 8) < 0.01 and ll == 12 and ml == 12, "layout: gaps on the grid")
    check(P.layout.ABOUT_H <= 170 and cb_ - ct_ >= 240, "layout: a short About me, a big character")
    local _, pTop, _, pBottom = edges(b.pic)
    check(math.abs((pTop - btop) - (bb - pBottom)) < 0.01, "layout: portrait centred in the banner")
    local _, f1 = edges(P.aboutCard.infoRows[1])
    local _, _, _, f3 = edges(P.aboutCard.infoRows[3])
    local AH = P.layout.ABOUT_H
    check(#P.aboutCard.infoRows == 3 and math.abs((f1 - (at + AH - P.layout.INFO_H)) - (at + AH - f3)) < 0.01,
        "layout: info rows centred under their divider")
    local x1 = edges(P.topCard.tiles[1])
    local _, _, x5 = edges(P.topCard.tiles[5])
    check(math.abs((x1 - tl) - (tr - x5)) < 0.01, "layout: Most played with centred in its card")
    -- (rows stretch between two anchors, which the stub doesn't follow: check where they start)
    local k1l, k1t = edges(P.kudosCard.rows[1])
    local _, _, _, kLast = edges(P.kudosCard.rows[#P.kudosCard.rows])
    check(k1l == cl_ + 2 and k1t == kt + 26 + 4 and kLast <= kb and kLast > kb - 38,
        "layout: kudos rows under the header, filling the card")
    local p1l = edges(pt[1])
    local _, _, p2r = edges(pt[2])
    check(math.abs((p1l - al) - 8) < 0.01 and math.abs((ar - p2r) - 8) < 0.01, "layout: profession tiles fill their card")
    local bkl, bkt, bkr, bkb = edges(book)
    check(bkl == al and bkt == at and bkr == kr and bkb == kb, "layout: the recipe book covers the profile's body")
    -- someone with nothing shared: their portrait, Inspect at the bottom
    local c = P.charCard
    local il, it_, ir, ib = edges(c.inspect)
    check(c.inspect:IsShown() and c.pic:IsShown() and not c.mini[1]:IsShown() and math.abs((il - cl_) - (cr_ - ir)) < 0.01
        and ib == cb_ - 16, "layout: nothing shared, Inspect centred at the bottom")
    local gl = edges(c.inspect.glass)
    check(c.inspect.label:GetText() == "Inspect" and math.abs((gl - il) - (ir - (gl + 14 + 5 + c.inspect.label:GetStringWidth()))) <= 1,
        "layout: the glass and the word are centred together")
    -- the character card (0.16): our numbers between our gear by default, a button above the weapons
    -- switches to the model
    local viewed = P.viewing
    P:Open(me)
    local vl, _, vr, vb = edges(c.viewBtn)
    local _, wt = edges(c.mini[#c.mini])
    check(c.title == nil and c.name == nil and c.miniInspect == nil and not c.inspect:IsShown() and c.mini[1]:IsShown()
        and not c.classIcon:IsShown() and c.stats:IsShown() and not c.model:IsShown() and c.viewBtn:IsShown()
        and c.viewBtn.label:GetText() == "Show model" and math.abs((vl - cl_) - (cr_ - vr)) < 0.01 and vb < wt,
        "layout: the character card shows our stats between our gear, a button above the weapons")
    STUB.Script(c.viewBtn, "OnClick")
    local ml_, mt_, mr_ = edges(c.model)
    local _, _, lcr = edges(c.mini[1])
    local rcl = edges(c.mini[#P.MINI.left + 1])
    check(c.model:IsShown() and not c.stats:IsShown() and c.viewBtn.label:GetText() == "Show stats"
        and mt_ == ct_ + 8 and math.abs((ml_ - cl_) - (cr_ - mr_)) < 0.01 and ml_ > lcr and mr_ < rcl,
        "layout: Show model puts our model between our gear")
    STUB.Script(c.viewBtn, "OnClick")
    check(c.stats:IsShown() and not c.model:IsShown(), "layout: and back to the stats")
    -- our own icons: what we're wearing now
    local wornBefore = STUB.worn
    STUB.worn = { [1] = 5001 }
    P:RefreshCharacter()
    check(c.mini[1].link and c.mini[1].link:find("Hitem:5001", 1, true) and c.mini[2].link == nil
        and c.mini[2]:IsShown(), "layout: our gear icons show what we wear")
    STUB.worn = { [1] = 5001, [2] = 5002 }
    STUB.Fire("PLAYER_EQUIPMENT_CHANGED", 2)
    check(c.mini[2].link and c.mini[2].link:find("Hitem:5002", 1, true), "layout: changing gear updates them straight away")
    -- an item the client hasn't loaded yet (Jake: "shoe knee's krol blade shows white and not purple outline"):
    -- white for now, asked for, and its own colour once it arrives
    do
        local hadItem = C_Item
        C_Item = C_Item or {}
        local I = C_Item
        local info, qual, nameBy, req = I.GetItemInfo, I.GetItemQualityByID, I.GetItemNameByID, I.RequestLoadItemDataByID
        local asked, loaded = {}, false
        I.GetItemInfo = function(id)
            if id == 5001 and loaded then return "Krol Blade", STUB.Link(5001, "Krol Blade", "a335ee"), 4, 60 end
        end
        I.GetItemNameByID = function(id) return id == 5001 and "Krol Blade" or nil end -- (the name is known, the rest isn't)
        I.GetItemQualityByID = function() return nil end
        I.RequestLoadItemDataByID = function(id) asked[id] = true end
        STUB.worn = { [1] = 5001 }
        P:RefreshCharacter()
        check(c.mini[1].border.__color[1] == 1 and c.mini[1].border.__color[2] == 1 and asked[5001] == true,
            "gear colour: an item the client hasn't loaded is white for now, and asked for (even with its name known)")
        loaded = true
        STUB.Fire("ITEM_DATA_LOAD_RESULT", 5001, true)
        STUB.Fire("ITEM_DATA_LOAD_RESULT", 5001, true)
        check(c.mini[1].border.__color[1] == 1, "gear colour: (items load in bursts: not redrawn for each)")
        STUB.Advance(1)
        check(math.abs(c.mini[1].border.__color[1] - 0.64) < 0.01 and math.abs(c.mini[1].border.__color[3] - 0.93) < 0.01
            and c.mini[1].link:find("Krol Blade", 1, true), "gear colour: and purple once it arrives, on the profile")
        I.GetItemInfo, I.GetItemQualityByID, I.GetItemNameByID, I.RequestLoadItemDataByID = info, qual, nameBy, req
        C_Item = hadItem
    end
    STUB.worn = wornBefore
    P:Open(viewed)

    -- our own profile: edit it
    P.playing = { 1, "x" }
    STUB.music = 1
    STUB.Script(P.mine, "OnClick")
    check(P.viewing == me and STUB.music == nil and b.edit:IsShown() and b.portraitBtn == nil and not b.whisper:IsShown(),
        "page: My profile shows ours with edit buttons, and stops the music")
    check(not P.kudosCard.give:IsShown(), "page: no kudos for ourselves")
    local cf
    local function edit(label)
        for _, e in ipairs(P:EditMenu()) do if e.text == label then return e.func() end end
        error("no " .. label)
    end
    edit("Status and About Me...")
    cf = UI.composeFrame
    cf.field1:SetText("Back from the Barrens")
    cf.field2:SetText("")
    STUB.Script(cf.submit, "OnClick")
    check(a.content.status == "Back from the Barrens" and a.content.about == nil and P:Get(me).status == "Back from the Barrens"
        and b.status:GetText() == "Back from the Barrens", "edit: status and About Me saved, an empty box clears")
    edit("Status and About Me...")
    cf.field1:SetText("")
    cf.field2:SetText("Hunter main.")
    STUB.Script(cf.submit, "OnClick")
    check(a.content.status == nil and a.content.about == "Hunter main." and not cf:IsShown(), "edit: the status can be cleared too")
    edit("Favorites...")
    check(cf.fieldMid:IsShown() and not cf.area:IsShown(), "edit: favorites are two one-line boxes")
    cf.field1:SetText("Molten Core")
    cf.fieldMid:SetText("Deadmines")
    STUB.Script(cf.fieldMid, "OnEnterPressed")
    check(a.content.fav1 == "Molten Core" and a.content.fav2 == "Deadmines" and not cf:IsShown()
        and P.aboutCard.infoRows[3].value:GetText() == "Deadmines", "edit: favorites, Enter in the last box saves")
    local roles = {}
    for _, e in ipairs(P:EditMenu()) do roles[#roles + 1] = e.text end
    check(table.concat(roles, "|"):find("Main role|   DPS|   Tank|   Heals|> No main role", 1, true), "edit: roles DPS, Tank, Heals")
    for _, e in ipairs(P:EditMenu()) do if e.text == "   Tank" then e.func() end end
    check(a.content.role == "T" and b.info:GetText():find("Tank", 1, true), "edit: main role")
    -- a nickname: big on the banner, our character's name beside it, everywhere
    edit("Nickname...")
    check(cf.field1:IsShown() and not cf.area:IsShown(), "nickname: one line")
    cf.field1:SetText("Jakey")
    STUB.Script(cf.submit, "OnClick")
    check(a.content.nick == "Jakey" and P:Get(me).nick == "Jakey" and b.name:GetText():find("Jakey", 1, true)
        and b.info:GetText():find("Jake|r", 1, true), "nickname: big on the banner, our character's name under it")
    check(P:Name("Jakealt-Realm") == "Jakey" and P:Name(me, true) == "Jakey (Jake)" and P:Name("Raider03-Realm") == "Raider03",
        "nickname: the whole account goes by it, others by their main")
    local mineRow
    for _, row in ipairs(P.list.rows) do if row.member == me then mineRow = row end end
    check(mineRow and mineRow.name:GetText():find("Jakey", 1, true) and mineRow.name:GetText():find("Jake|r", 1, true),
        "nickname: the members list shows it with the character's name")
    P.searchBox:SetText("jakey")
    STUB.Script(P.searchBox, "OnTextChanged")
    check(P.list.rows[1].member == me, "nickname: the search finds it")
    P.searchBox:SetText("")
    STUB.Script(P.searchBox, "OnTextChanged")
    edit("Portrait...") -- 0.16: in the Edit profile menu
    local pk = UI.pickerFrame
    check(pk:IsShown() and pk.pageText:GetText() == "Page 1 of 4" and pk.cells[96]:IsShown() and pk.cells[97] == nil
        and pk.nav:IsShown(), "edit: portrait picker: ours, then the client's classic icons, in pages")
    check(#P:IconChoices() == 48 + 300 and P:IconChoices()[49] == 139001,
        "edit: the client's classic-art icons as file IDs, no repeats, nothing newer")
    STUB.Script(pk.next, "OnClick")
    check(pk.cells[1].index == 97 and pk.cells[1].icon.__texture == 139049, "edit: next page")
    STUB.Script(pk, "OnMouseWheel", 1)
    check(pk.page == 1 and not pk.prev:IsEnabled(), "edit: the mouse wheel turns pages")
    STUB.Script(pk.cells[25], "OnClick")
    check(a.content.icon == 134169 and P:Portrait(me) == 134169 and P:Portrait("Jakealt-Realm") == 134169 and not pk:IsShown()
        and b.pic.icon.__texture == 134169, "edit: picking a portrait, for the whole account")
    edit("Portrait...") -- 0.16: in the Edit profile menu
    STUB.Script(pk.next, "OnClick")
    STUB.Script(pk.cells[1], "OnClick")
    edit("Portrait...") -- 0.16: in the Edit profile menu
    check(a.content.icon == 139049 and pk.page == 2 and pk.cells[1].selected, "edit: the picker opens on the page with ours")
    edit("Portrait...") -- 0.16: in the Edit profile menu
    edit("Color...")
    check(pk:IsShown() and pk.cells[1].tip == "Class color" and pk.cells[10]:IsShown() and not pk.cells[11]:IsShown()
        and not pk.nav:IsShown(), "edit: color picker reuses the grid")
    STUB.Script(pk.cells[8], "OnClick")
    check(a.content.color == 7 and b.washColor[1] == P.COLORS[7][1], "edit: picking a color (the banner's wash, 0.16)")
    edit("Color...")
    STUB.Script(pk.cells[1], "OnClick")
    check(a.content.color == nil, "edit: back to class color")
    local songs = P:SongMenu()
    check(#songs == #P.SONGS + 1, "edit: song menu lists every song")
    songs[3].func()
    check(a.content.song == 2 and STUB.music == 53211 and b.song:GetText() == "Song: Stormwind", "edit: picking a song plays it")
    P:Open("Raider03-Realm")
    P:Open(me)
    check(STUB.music == nil and b.play:IsShown(), "song: our own doesn't play by itself")
    P:SongMenu()[1].func()
    check(a.content.song == nil and STUB.music == nil and not b.play:IsShown(), "edit: No song")

    -- our Most played with: automatic, nothing to pick
    local ours = P.topCard.tiles
    check(ours[4].member == "Raider08-Realm" and not ours[5]:IsShown() and P.topCard.meta:GetText() == "",
        "most played: ours, automatic, no empty slots")
    STUB.Script(ours[4], "OnEnter")
    check(table.concat(GameTooltip.lines, "|"):find("Doesn't have Pog Guild Tools yet", 1, true), "most played: says who doesn't have it")
    STUB.Script(ours[4], "OnClick")
    check(P.viewing == me, "most played: no profile to open without Pog Raid")
    local shown
    local realShow = UI.ShowMenu
    UI.ShowMenu = function(_, e) shown = e end
    -- our characters: forget one
    STUB.Script(P.aboutCard.infoRows[1], "OnClick")
    UI.ShowMenu = realShow
    check(P.aboutCard.infoRows[1].value:GetText() == "Jakealt" and shown[#shown].text == "Jakealt isn't mine any more",
        "accounts: our characters, and a way to let one go")
    shown[#shown].func()
    check(not P:IsMine("Jakealt-Realm") and P:Get(me).chars == nil and P.aboutCard.infoRows[1].value:GetText() == "just this one",
        "accounts: a character let go leaves the account")

    -- songs: off in Settings, and leaving the page stops them
    ns.db.settings.profileSongs = false
    P:Open("Raider03-Realm")
    check(STUB.music == nil, "song: off in Settings, nothing plays")
    ns.db.settings.profileSongs = true
    P:Open(me)
    P:Open("Raider03-Realm")
    check(STUB.music == 53211, "song: (playing)")
    Editor:ShowTab("home")
    check(STUB.music == nil, "song: leaving the page stops it")
    -- closing the window stops it, and it stays off while the window is closed (0.16.9, Jake: "playing profile
    -- music when the addon is closed"): the page was still flagged shown, so a guildie's profile or kudos
    -- arriving in the background redrew it and started the song again
    P:Open("Raider03-Realm")
    check(STUB.music == 53211 and P.page:IsVisible(), "song: (playing again)")
    Editor.frame:Hide()
    check(STUB.music == nil and P.page:IsShown() and not P.page:IsVisible(), "song: closing the window stops it")
    local refreshes, realRefresh = 0, P.Refresh
    P.Refresh = function(...) refreshes = refreshes + 1 return realRefresh(...) end
    Sync:Apply(Sync.collections.kudos, { id = "Raider09-Realm:5:Raider03-Realm", rev = ns.Now() + 2, by = "Raider09-Realm", author = "Raider09-Realm",
        t = ns.Now(), to = "Raider03-Realm", kind = 5, n = 1, wk = P.Week(), msg = "While you were out" })
    P:Changed()
    check(STUB.music == nil and refreshes == 0, "song: news arriving with the window closed doesn't redraw the page or start the song")
    P:Refresh()
    check(STUB.music == nil, "song: nor does anything else that redraws it while it's closed")
    P.Refresh = realRefresh
    Editor:Toggle("profiles")
    check(Editor.frame:IsShown() and STUB.music == 53211, "song: opening the window on that profile plays it again")
    -- a profile asked for while the window is closed opens the window (the page being flagged shown isn't enough)
    Editor.frame:Hide()
    STUB.music = nil
    P:Open("Raider03-Realm")
    check(Editor.frame:IsShown() and P.page:IsVisible() and Editor.currentTab == "profiles" and STUB.music == 53211,
        "profile: asking for one with the window closed opens the window")
    Sync:Store("kudos")["Raider09-Realm:5:Raider03-Realm"] = nil
    Sync.index = nil
    -- the same for every page: closed means no redrawing in the background
    Editor:ShowTab("home")
    Editor.frame:Hide()
    local homeRefreshes, realHome = 0, ns.Home.Refresh
    ns.Home.Refresh = function(...) homeRefreshes = homeRefreshes + 1 return realHome(...) end
    ns.Home:Changed()
    ns.Home:OnChat("anyone on?", "Raider03-Realm")
    check(homeRefreshes == 0, "home: nothing is redrawn while the window is closed")
    Editor:Toggle("home")
    check(homeRefreshes >= 1 and Editor.frame:IsShown(), "home: opening the window redraws it")
    ns.Home.Refresh = realHome
    table.remove(ns.db.guild.chat, 1)
    Editor:ShowTab("home")
    STUB.music = nil

    -- View profile from names elsewhere
    local entries = ns.Roster:PlayerEntries("Raider03-Realm")
    check(entries[2].text == "View profile" and ns.Roster:PlayerEntries("Raider20-Realm")[2].text ~= "View profile",
        "names: roster menu has View profile, only for people with Pog Raid")
    entries[2].func()
    check(Editor.currentTab == "profiles" and P.viewing == "Raider03-Realm", "names: and it opens their profile")

    STUB.music = nil
    Editor:ShowTab("home")
end

-- Poisons, group pop-ups, guild-wide recent loot ---------------------------------------
do
    local Sync, Home, C = ns.Sync, ns.Home, ns.Crafting
    local now = ns.Now()

    -- Poisons (and Lockpicking) aren't professions here
    local parsed = C.ParseList("Poisons:100:300|Alchemy:50:75|Lockpicking:20:300")
    check(#parsed == 1 and parsed[1].name == "Alchemy", "crafting: Poisons and Lockpicking left out of shared lists")
    GetProfessions = function() return 1, nil, nil, 2 end
    GetProfessionInfo = function(i) return unpack(({ { "Poisons", 1, 100, 300 }, { "Alchemy", 2, 50, 75 } })[i]) end
    local mine = C:ReadProfessions()
    check(#mine == 1 and mine[1].name == "Alchemy", "crafting: and not read as ours")
    GetProfessions, GetProfessionInfo = nil, nil
    Sync:Apply(Sync.collections.recipes, { id = "Raider07-Realm:Poisons", rev = now, by = "Raider07-Realm",
        author = "Raider07-Realm", t = now, prof = "Poisons", ids = C.Pack({ 16665 }) })
    C.index = nil
    local found = false
    for _, hit in ipairs(C:Search("arcanite")) do
        for _, cr in ipairs(hit.crafters) do if cr.name == "Raider07-Realm" then found = true end end
    end
    check(not found and C:Directory().Poisons == nil, "crafting: nobody's Poisons in search or the directory")

    -- a guildie posts a group: a pop-up fades in above the chat box
    local T = ns.GroupToast
    local function listing(id, who, t, extra)
        local r = { id = id, rev = t, by = who, author = who, t = t, what = "Deadmines", need = "healer",
            exp = t + 2700, size = 2, max = 5 }
        for k, v in pairs(extra or {}) do r[k] = v end
        return Sync:Apply(Sync.collections.lfg, r)
    end
    listing("lfg-t1", "Raider03-Realm", now)
    local f = T.frame
    check(f and f:IsShown() and f.text:GetText():find("Raider03", 1, true) and f.text:GetText():find("is forming a group for Deadmines", 1, true)
        and f.sub:GetText() == "needs healer  2/5", "toast: a guildie's new group pops up")
    check(not f.two and f:GetHeight() == 50 and f:GetWidth() >= T.MIN_W and f:GetWidth() <= T.MAX_W
        and f.text:GetWidth() == f:GetWidth() - 62 and f.text:GetStringWidth() <= f.text:GetWidth(), "toast: wide enough for its line")
    check(f:GetAlpha() == 0, "toast: starts see-through")
    T:Step(0.15)
    local half = f:GetAlpha()
    T:Step(0.3)
    check(half > 0.3 and half < 0.7 and f:GetAlpha() == 1 and f:IsShown(), "toast: fades in and stays")
    T:Step(7.8)
    check(f:GetAlpha() < 1 and f:GetAlpha() > 0 and f:IsShown(), "toast: fades out after a few seconds")
    f.age = 1
    f.hover = true
    T:Step(30)
    check(f:IsShown(), "toast: stays while hovered")
    f.hover = false
    T:Step(10)
    check(not f:IsShown(), "toast: then fades away")
    listing("lfg-t1", "Raider03-Realm", now, { rev = now + 1, size = 3 })
    check(not f:IsShown(), "toast: once per group, not for every update")
    listing("lfg-old", "Raider04-Realm", now - 600)
    check(not f:IsShown(), "toast: not for groups caught up on at login")
    listing("lfg-mine", "Jake-Realm", now)
    check(not f:IsShown(), "toast: not for our own group")
    ns.db.settings.groupToasts = false
    listing("lfg-off", "Raider05-Realm", now)
    check(not f:IsShown(), "toast: can be turned off in Settings")
    ns.db.settings.groupToasts = true
    -- clicking asks to join; right-click dismisses
    listing("lfg-t2", "Raider06-Realm", now)
    STUB.sent = {}
    STUB.Script(f, "OnClick", "LeftButton")
    check(ns.Social.requested["lfg-t2"] and STUB.sent[1] and STUB.sent[1].text == "Jlfg-t2" and STUB.sent[1].target == "Raider06"
        and f.sub:GetText() == "Asked to join", "toast: click to ask to join")
    T:Step(3)
    check(not f:IsShown(), "toast: leaves soon after")
    listing("lfg-long", "Raider07-Realm", now, { what = ("Farming Devilsaur leather in Un'Goro, all welcome!"):sub(1, 50) })
    local _, st, _, sh = STUB.rect(f.sub)
    local _, ft, _, fh = STUB.rect(f)
    check(f.two and f:GetWidth() == T.MAX_W and f:GetHeight() == 64 and (st - sh) > (ft - fh),
        "toast: a long title wraps to a second line, the rest still inside")
    listing("lfg-t3", "Raider08-Realm", now)
    check(not f.two and f:GetHeight() == 50, "toast: back to one line for a short one")
    STUB.Script(f, "OnClick", "RightButton")
    check(not f:IsShown(), "toast: right-click dismisses")
    STUB.sent = {}

    -- recent loot from the whole guild: everyone shares their own drops
    local blue = STUB.Link(22001, "Shared Blue", "0070dd")
    Home:OnLoot("Jake", blue)
    local ours
    for _, rec in pairs(Sync:Store("drops")) do if rec.item == blue and rec.author == "Jake-Realm" then ours = rec end end
    check(ours and ours.q == 3, "drops: our own blue drop is shared")
    local function drop(id, who, link, t, q)
        return Sync:Apply(Sync.collections.drops, { id = id, rev = t, by = who, author = who, t = t, item = link, q = q or 3 })
    end
    check(drop("d1", "Raider09-Realm", STUB.Link(22002, "Far Away Epic"), now + 5, 4), "drops: a guildie's drop arrives")
    local recent = Home:RecentLoot()
    check(recent[1].player == "Raider09-Realm" and recent[1].itemID == 22002, "drops: a guildie's drop shows, though we weren't with them")
    local partyBlue = STUB.Link(22003, "Party Blue", "0070dd")
    Home:OnLoot("Raider10", partyBlue)
    drop("d2", "Raider10-Realm", partyBlue, ns.Now() + 30)
    local n = 0
    for _, e in ipairs(Home:RecentLoot()) do if e.itemID == 22003 then n = n + 1 end end
    check(n == 1, "drops: seen in our group and shared, it shows once")
    check(not drop("d3", "Raider11-Realm", STUB.Link(22004, "Green", "1eff00"), now, 2)
        and not Sync:Apply(Sync.collections.drops, { id = "d4", rev = now, by = "Raider12-Realm", author = "Raider11-Realm",
            t = now, item = blue, q = 3 }) and not drop("d5", "Raider11-Realm", "not an item", now),
        "drops: greens, someone else's and junk refused")
    check(not drop("d6", "Raider11-Realm", STUB.Link(22005, "Yesterday"), now - 90000, 4), "drops: older than a day refused")
    SlashCmdList.POGRAID("home")
    Home:Refresh()
    local shown = false
    for _, row in ipairs(Home.lootCard.rows) do
        if row.item and row.item.itemID == 22002 then shown = true end
    end
    check(shown, "drops: on the Home page")
    Editor:ShowTab("boards")
end

-- Bug reports ----------------------------------------------------------------------------
do
    local Bug = ns.Bug
    Bug:Clear()
    ns.On("POG_TEST_BREAK", function() error("PogRaid/Home.lua:42: attempt to index a nil value", 0) end)
    STUB.stack = "Interface/AddOns/PogRaid/Home.lua:42: in function <Interface/AddOns/PogRaid/Home.lua:40>\n[C]: in function 'pcall'"
    check(not pcall(STUB.Fire, "POG_TEST_BREAK") and not pcall(STUB.Fire, "POG_TEST_BREAK"), "bug: handler errors still reach the game's handler")
    local list = ns.db.errors
    check(#list == 1 and list[1].count == 2 and list[1].msg == "PogRaid/Home.lua:42: attempt to index a nil value",
        "bug: an event handler's error is kept once, with a count")
    STUB.Advance(1)
    check(not pcall(geterrorhandler(), "Interface/AddOns/PogRaid/Crafting.lua:7: bad argument"), "bug: timer/click errors pass through")
    check(#list == 2 and list[1].msg == "PogRaid/Crafting.lua:7: bad argument" and list[1].stack:find("Home.lua:42", 1, true) ~= nil,
        "bug: errors outside handlers are kept too, with our stack lines")
    STUB.stack = "Interface/AddOns/OtherAddon/x.lua:1: in main chunk"
    pcall(geterrorhandler(), "Interface/AddOns/OtherAddon/x.lua:1: not ours")
    check(#list == 2, "bug: other addons' errors are left alone")
    local report = Bug:Report()
    check(report:find("Pog Guild Tools " .. ns.VERSION, 1, true) and report:find("This session:", 1, true) and report:find("[x2]", 1, true)
        and report:find("    PogRaid/Home.lua:42: in function", 1, true), "bug: report has version, counts and stack lines")
    Bug.session = {}
    check(Bug:Report():find("Earlier:", 1, true) and not Bug:Report():find("This session:", 1, true), "bug: older errors listed as earlier")
    for i = 1, 30 do Bug.Record("PogRaid/X.lua:" .. i .. ": e" .. i) end
    check(#list == Bug.KEEP, "bug: keeps the last 25 different errors")
    SlashCmdList.POGRAID("bug")
    check(PogRaidCopy and PogRaidCopy:IsShown() and PogRaidCopy.edit:GetText():find("X.lua:30", 1, true) ~= nil, "bug: /pog bug opens the copy box")
    PogRaidCopy:Hide()
    SlashCmdList.POGRAID("bug clear")
    check(#ns.db.errors == 0 and Bug:Report():find("No Pog Guild Tools errors recorded.", 1, true) ~= nil, "bug: /pog bug clear empties it")
    STUB.stack = nil

    -- performance lines for /pog probe
    C_AddOnProfiler = {
        IsEnabled = function() return true end,
        GetAddOnMetric = function(_, m) return ({ [0] = 0.012, [1] = 0.009, [4] = 3.24, [6] = 0 })[m] end,
        GetOverallMetric = function() return 0.6 end,
    }
    UpdateAddOnMemoryUsage = function() end
    GetAddOnMemoryUsage = function(name) return name == "PogRaid" and 1843.2 or 0 end
    local perf = table.concat(Bug:Performance(), "\n")
    check(perf:find("0.012 ms a frame on average (2% of all addons)", 1, true) and perf:find("slowest 3.2 ms", 1, true)
        and perf:find("memory: 1.8 MB, shared records:", 1, true), "probe: CPU time and memory")
    C_AddOnProfiler, UpdateAddOnMemoryUsage, GetAddOnMemoryUsage = nil, nil, nil
    check(Bug:Performance()[1]:find("isn't available", 1, true) ~= nil, "probe: says so when the profiler is missing")
end

-- Names and catching up after missed messages ----------------------------------------------
do
    check(ns.SameName("Flyne", "Flyne Lee") and ns.SameName("Flyne Lee", "Flyne") and ns.SameName("Jake", "Jake-Realm"),
        "names: a first name matches its full name")
    check(not ns.SameName("Keeb Pog", "Keeb Sixseven") and not ns.SameName("Flyne", "Flynn Lee") and not ns.SameName("Flyne", nil),
        "names: different characters stay different")
    local n = #STUB.guild
    table.insert(STUB.guild, { name = "Flyne Lee", rankIndex = 2, level = 20, online = true, class = "WARRIOR" })
    table.insert(STUB.guild, { name = "Keeb Pog", rankIndex = 0, level = 18, online = false, class = "MAGE" })
    table.insert(STUB.guild, { name = "Keeb Sixseven", rankIndex = 0, level = 18, online = true, class = "PRIEST" })
    table.insert(STUB.guild, { name = "Tam One", rankIndex = 3, level = 5, online = false, class = "MAGE" })
    table.insert(STUB.guild, { name = "Tam Two", rankIndex = 3, level = 5, online = false, class = "MAGE" })
    ns.Roster:ScanGuild()
    local A = ns.Attendance
    check(A:Key("Flyne") == "Flyne Lee" and A:Key("Flyne Lee") == "Flyne Lee", "names: a bare first name finds its guild member")
    check(A:Key("Keeb") == "Keeb Sixseven", "names: of two with the same first name, the online one")
    check(A:Key("Tam") == "Tam" and A:Key("Stranger") == "Stranger", "names: ambiguous or unknown names are left alone")
    check(ns.Loot:ParseChat("Flyne receives loot: " .. STUB.Link(19019, "Thunderfury") .. ".") == "Flyne"
        and A:Key(ns.Loot:ParseChat("Flyne receives loot: " .. STUB.Link(19019, "Thunderfury") .. ".")) == "Flyne Lee",
        "names: a loot line's first name is logged under the full name")
    for _ = 1, 5 do table.remove(STUB.guild, n + 1) end
    ns.Roster:ScanGuild()

    -- a loading screen: show our fingerprint again soon, at most once a minute
    local function fingerprints()
        local k = 0
        for _, m in ipairs(STUB.sent) do
            if m.text:sub(1, 1) == "Y" and m.text:sub(4, 4) == "A" and m.text:sub(6, 6) == "F" then k = k + 1 end
        end
        return k
    end
    ns.Sync.missedAt = nil
    STUB.sent = {}
    STUB.Fire("PLAYER_ENTERING_WORLD", true, false)
    STUB.Advance(20)
    check(fingerprints() == 0, "catch-up: logging in doesn't count as a missed moment")
    STUB.Fire("PLAYER_ENTERING_WORLD", false, false)
    STUB.Advance(20)
    check(fingerprints() == 1, "catch-up: after a loading screen we show our fingerprint")
    STUB.Fire("PLAYER_ENTERING_WORLD", false, false)
    STUB.Advance(20)
    check(fingerprints() == 1, "catch-up: at most once a minute")

    -- a multi-part message that never finishes means we missed something
    STUB.Advance(61)
    STUB.sent = {}
    STUB.Fire("CHAT_MSG_ADDON", "PogRaid", "YQzAB" .. ("x"):rep(240), "GUILD", "Raider03-Realm")
    STUB.Advance(32)
    STUB.Advance(16)
    check(fingerprints() == 1 and (ns.Comm.stats.lost or 0) >= 1, "catch-up: an incomplete message brings a fingerprint")
    STUB.sent = {}
end

-- Wishlist ---------------------------------------------------------------------------------
do
    local D = ns.Wishlist
    local Sync = ns.Sync
    STUB.bags, STUB.worn = {}, {}
    STUB.equip = { [9001] = "INVTYPE_CLOAK", [9002] = "INVTYPE_FINGER", [9010] = "INVTYPE_FINGER", [9011] = "INVTYPE_FINGER",
        [9012] = "INVTYPE_FINGER", [9004] = "INVTYPE_WEAPON", [9005] = "INVTYPE_FEET", [9006] = "INVTYPE_WAIST",
        [9100] = "INVTYPE_HEAD", [9050] = "", [9007] = "INVTYPE_CLOAK", [9008] = "INVTYPE_CLOAK" }
    local ILVL = { [9001] = 20, [9007] = 25, [9003] = 22, [9005] = 24 }
    local requested = {}
    C_Item = C_Item or {}
    C_Item.GetItemCount = function(id) return STUB.bags[id] or 0 end
    C_Item.GetItemIconByID = function(id) return 1000 + id end
    C_Item.GetItemInfoInstant = function(id)
        if STUB.equip[id] then return id, "Armor", "Cloth", STUB.equip[id], 1000 + id end
    end
    C_Item.GetItemInfo = function(id)
        if ILVL[id] then return "Item " .. id, STUB.Link(id, "Item " .. id, "1eff00"), 2, ILVL[id] end
    end
    C_Item.RequestLoadItemDataByID = function(id) requested[id] = true end
    GetInventoryItemID = function(unit, slot) return STUB.worn[slot] end
    ForeverDungeonJournal_NS = nil

    ns.Editor:ShowTab("wishlist")
    local doll, side, browse = D.doll, D.side, D.browse
    local function slotB(id)
        for _, b in ipairs(doll.slots) do if b.slot.id == id then return b end end
    end
    local function sideRow(name)
        for _, r in ipairs(side.rows) do if r.name:GetText() == name then return r end end
    end
    check(doll:IsShown() and not browse:IsShown() and #doll.slots == 17 and D.title:GetText() == "Wishlist 1"
        and D.meta == nil and side.rows[2].count == nil and side.note:IsShown(),
        "wishlist: its own tab, a sheet of 17 empty slots, no counts")
    local names = {}
    for i, r in ipairs(side.rows) do names[i] = r.name:GetText() end
    check(D.addBox.placeholder:GetText() == "Search...", "wishlist: the box says Search...")
    check(table.concat(names, ",") == "Wishlist 1,Where to get them,Head,Neck,Shoulder,Back,Chest,Wrist,Hands,Waist,Legs,Feet,Finger,Trinket,Main Hand,Off Hand,Ranged"
        and side.rows[3].icon.__texture == "slot-HeadSlot",
        "wishlist: the side lists the wishlist we're on, where to get them (0.16), then each kind of slot")
    check(slotB(1).name:GetText() == "Head" and slotB(1).icon.__texture == "slot-HeadSlot" and not slotB(1).check:IsShown(),
        "wishlist: empty slots show the game's empty slot art and their name")

    -- layout: two mirrored columns, evenly spaced, the model between them
    local cl, ct, cw, ch = STUB.rect(D.card)
    local L = D.layout
    local okCols = true
    local n = { 0, 0, 0 }
    for _, b in ipairs(doll.slots) do
        local side_ = b.slot.side
        n[side_] = n[side_] + 1
        if side_ ~= 3 then
            local _, t = STUB.rect(b)
            local il = STUB.rect(b.icon)
            local want = side_ == 1 and cl + L.EDGE or cl + cw - L.EDGE - L.SLOT
            if not near(il, want) or not near(ct - t, L.SLOT_TOP + (n[side_] - 1) * L.PITCH) then okCols = false end
        end
    end
    check(okCols and n[1] == 7 and n[2] == 7 and n[3] == 3 and slotB(10).slot.side == 1,
        "wishlist: 7 armour slots a side (Hands on the left), 16px from the card's edges")
    -- the weapons: a row along the bottom, like the character pane (0.16.5; Ranged used to hang alone under the left column)
    local mhI, mhT = STUB.rect(slotB(16).icon)
    local _, ohT = STUB.rect(slotB(17))
    local ohL, _, ohW = STUB.rect(slotB(17))
    local ohI = STUB.rect(slotB(17).icon)
    local rI, rT = STUB.rect(slotB(18).icon)
    local rowY = L.SLOT_TOP + 8 * L.PITCH
    local _, mhBT = STUB.rect(slotB(16))
    local _, rBT = STUB.rect(slotB(18))
    check(near(ct - mhBT, rowY) and near(ct - ohT, rowY) and near(ct - rBT, rowY), "wishlist: the three weapons share the bottom row")
    check(near(mhI, cl + L.EDGE) and near(rI, cl + cw - L.EDGE - L.SLOT) and near(ohL + ohW / 2, cl + cw / 2, 0.5) and near(ohI, ohL),
        "wishlist: Main Hand under the left column, Ranged under the right, Off Hand centred")
    check(slotB(16).name.__justifyH == "LEFT" and slotB(17).name.__justifyH == "LEFT" and slotB(18).name.__justifyH == "RIGHT"
        and mhI + L.SLOT + 10 + 140 <= ohL and ohL + ohW <= rI - 10 - 140 + 0.5,
        "wishlist: their names don't run into each other (Ranged mirrored like the right column)")
    check(near(L.SLOT_TOP, ch - (L.SLOT_TOP + 8 * L.PITCH + L.SLOT), 1), "wishlist: the columns are centred top to bottom")
    local model = doll.model
    local ml, mt, mw = STUB.rect(model)
    check(model and ml >= cl + L.EDGE + L.SLOT and ml + mw <= cl + cw - L.EDGE - L.SLOT and near((ml - cl) + mw / 2, cw / 2)
        and mw >= 400, "wishlist: the model spans the space between the icons, centred (wide shoulders don't clip)")
    check(model:GetFrameLevel() < slotB(1):GetFrameLevel() and model:GetFrameLevel() < slotB(10):GetFrameLevel(),
        "wishlist: the model sits behind the slots, so their names and clicks stay on top")
    check(model.__unit == "player", "wishlist: the model is your character")
    -- the art fills the whole card, behind the slots too
    C_Texture = { GetAtlasInfo = function(name)
        if name:find("^dressingroom%-background%-") then return { file = 55, width = 400, height = 600,
            leftTexCoord = 0, rightTexCoord = 1, topTexCoord = 0, bottomTexCoord = 1 } end
    end }
    D:Refresh()
    local art = D.backdrop.art
    local al, at, aw, ah = STUB.rect(art)
    check(art:IsShown() and art.__texture == 55 and near(al, cl) and near(at, ct) and near(aw, cw) and near(ah, ch)
        and doll.backdrop == nil, "wishlist: the art fills the whole card, item slots included")
    C_Texture = nil
    D:Refresh()

    -- shift-click while the box has focus: the item goes to its slot
    D.addBox:SetFocus()
    ChatEdit_InsertLink(STUB.Link(9001, "Cape of the Wanderer", "0070dd"))
    local mine = D:Mine()
    local back = slotB(15)
    check(#mine == 1 and mine[1].id == 9001 and mine[1].slot == 15 and not mine[1].got, "wishlist: a shift-clicked cape goes in the Back slot")
    check(back.name:GetText():find("Cape of the Wanderer", 1, true) and back.name:GetText():find("0070dd", 1, true)
        and back.icon.__texture == 10001 and near(back.border.__color[3], 0xdd / 255, 0.01) and near(back.border.__color[1], 0, 0.01),
        "wishlist: the slot shows the icon, the quality-coloured name and border")
    check(model.__tried[#model.__tried]:find("Hitem:9001", 1, true),
        "wishlist: the model tries the item on")
    local dressings = model.__dressed
    D:Refresh()
    check(model.__dressed == dressings, "wishlist: the model is only dressed again when the list changes")
    STUB.printed = {}
    D.addBox:SetText(STUB.Link(9001, "Cape of the Wanderer", "0070dd"))
    check(#mine == 1 and D.addBox:GetText() == "" and #STUB.printed == 0, "wishlist: the same click reaching the box adds nothing more")
    STUB.Advance(2)
    D.addBox:SetText(STUB.Link(9001, "Cape of the Wanderer", "0070dd"))
    check(#mine == 1 and printedContains("already on your wishlist"), "wishlist: adding it again later says it's there")
    D.addBox:SetText(STUB.Link(9050, "Linen Cloth", "ffffff"))
    check(#mine == 1 and printedContains("only gear goes on your wishlist"), "wishlist: only gear")
    D.addBox:ClearFocus()
    ChatEdit_InsertLink(STUB.Link(9002, "Ring", "1eff00"))
    check(#mine == 1, "wishlist: shift-clicks into chat don't add")

    -- rings fill both finger slots, then replace the first
    D:AddLink(STUB.Link(9010, "Ring A"))
    D:AddLink(STUB.Link(9011, "Ring B"))
    check(D:Find(9010).slot == 11 and D:Find(9011).slot == 12, "wishlist: two rings take both finger slots")
    STUB.printed = {}
    D:AddLink(STUB.Link(9012, "Ring C"))
    check(not D:Find(9010) and D:Find(9012).slot == 11 and printedContains("replaces"), "wishlist: a third ring replaces the first")
    D:Remove(9011)
    D:Remove(9012)

    -- shared: what we still want, by item ID
    local function shared() return D:WantedBy(Sync:Me()) end
    check(#shared() == 1 and shared()[1] == 9001, "wishlist: shared with the guild")
    local rec = Sync:Store("wish")[Sync:Me()]
    check(rec and rec.id == Sync:Me() and #rec.ids == 4, "wishlist: one record per player, 4 characters an item")

    -- the journal: where things drop, and every item for a slot
    ForeverDungeonJournal_NS = { DB = {
        ["The Stockade"] = { level = "22-30", bosses = {
            { name = "Bazil Thredd", loot = { { 9001, "Cape of the Wanderer", "Back", 3 }, { 9003, "Bracers", "Wrist, Cloth", 2 },
                { 9060, "Prison Key", "Quest Item", 1 } } },
            { name = "Trash Drops", trash = true, loot = { { 9004, "Dagger", "One-Hand, Dagger", 2 }, { 9008, "Old Cloak", "Back", 2 } } },
        }, quests = { { id = 1, name = "The Fury Runs Deep", rewardItems = { { 9005, "Boots", 2 } } } } },
        ["Ragefire Chasm"] = { level = "13-18", bosses = { { name = "Taragaman", loot = { { 9006, "Belt", "Waist", 3 },
            { 9007, "Fiery Cloak", "Back", 3 } } } } },
    } }
    D:Refresh()
    check(back.sub:GetText() == "Bazil Thredd, The Stockade", "wishlist: each item says where it drops")
    check(not side.note:IsShown() and D.Counts == nil, "wishlist: with the journal, the note goes (and nothing counts the journal)")
    STUB.Script(sideRow("Back"), "OnClick")
    check(D.list.name == "Back" and D.title:GetText() == "Back" and browse.rows[3]:IsShown() and not browse.rows[4]:IsShown() and browse:IsShown()
        and not doll:IsShown() and not D.backdrop.glow:IsShown(), "wishlist: picking a slot lists its items")
    local order = {}
    for i = 1, 3 do order[i] = browse.rows[i].data.id end
    check(table.concat(order, ",") == "9007,9001,9008" and browse.rows[1].right:GetText() == "ilvl 25"
        and browse.rows[3].right:GetText() == "" and requested[9008], "wishlist: best item level first, unknown last (and asked for)")
    check(browse.rows[1].sub:GetText() == "Taragaman, Ragefire Chasm" and browse.rows[3].sub:GetText() == "Trash, The Stockade"
        and browse.rows[2].right2:GetText() == "on your wishlist" and browse.rows[1].right2:GetText() == "Cloth",
        "wishlist: where each drops, ours marked, the kind of item")
    STUB.Script(browse.rows[1], "OnEnter")
    check(GameTooltip.lines[#GameTooltip.lines] == "Taragaman, Ragefire Chasm", "wishlist: the tooltip says where it drops")
    STUB.printed = {}
    STUB.Script(browse.rows[1], "OnClick", "LeftButton")
    check(D:Find(9007) and D:Find(9007).slot == 15 and not D:Find(9001) and printedContains("replaces")
        and browse.rows[1].right2:GetText() == "on your wishlist", "wishlist: clicking an item puts it in its slot")
    STUB.Script(browse.rows[1], "OnClick", "LeftButton")
    check(not D:Find(9007), "wishlist: clicking it again takes it off")
    STUB.Script(browse.rows[2], "OnClick", "LeftButton")
    check(D:Find(9001) and D:Find(9001).slot == 15, "wishlist: (the cape back on)")

    -- searching: gear by name, best item level first
    D.addBox:SetText("cloak")
    check(D.search == "cloak" and browse:IsShown() and D.title:GetText() == 'Search: "cloak"'
        and browse.rows[1].data.id == 9007 and browse.rows[2].data.id == 9008 and not browse.rows[3]:IsShown()
        and not sideRow("Back").sel:IsShown(), "wishlist: Search finds gear by name")
    D.addBox:SetText("c")
    check(D.search == nil, "wishlist: (two letters at least)")
    D.addBox:SetText("zzz")
    check(browse.empty:IsShown() and browse.empty:GetText() == "No gear by that name.", "wishlist: nothing found says so")
    D.addBox:SetText("prison")
    check(not browse.rows[1]:IsShown(), "wishlist: search finds gear only")
    STUB.Script(sideRow("Head"), "OnClick")
    check(D.addBox:GetText() == "" and D.search == nil and D.list.name == "Head", "wishlist: picking a slot clears the search")
    D.addBox:SetText("cape")
    D.addBox:SetText("")
    check(D.search == nil and D.list.name == "Head", "wishlist: clearing the search goes back")

    -- the sheet: an empty slot opens its list, an item's menu can too
    STUB.Script(sideRow("Wishlist 1"), "OnClick")
    check(D.list == nil and doll:IsShown() and D.backdrop.glow:IsShown(), "wishlist: back to the sheet")
    STUB.Script(slotB(8), "OnClick", "LeftButton")
    check(D.list and D.list.name == "Feet" and browse.rows[1].data.id == 9005
        and browse.rows[1].sub:GetText() == "Quest: The Fury Runs Deep, The Stockade", "wishlist: an empty slot opens its list")
    STUB.Script(browse.rows[1], "OnClick", "LeftButton")
    check(D:Find(9005) and D:Find(9005).slot == 8, "wishlist: (boots on)")
    STUB.Script(slotB(12), "OnClick", "LeftButton")
    check(D.list.name == "Finger", "wishlist: the second ring slot opens the rings")
    STUB.Script(sideRow("Wishlist 1"), "OnClick")
    local entries
    local show = ns.UI.ShowMenu
    ns.UI.ShowMenu = function(_, e) entries = e end
    STUB.Script(back, "OnClick", "LeftButton")
    ns.UI.ShowMenu = show
    local browseEntry
    for _, e in ipairs(entries or {}) do if e.text == "Browse Back" then browseEntry = e end end
    check(browseEntry ~= nil, "wishlist: an item's menu offers its slot's list")
    browseEntry.func()
    check(D.list.name == "Back", "wishlist: and opens it")
    STUB.Script(sideRow("Wishlist 1"), "OnClick")

    -- getting it checks it off; the guild sees only what's still wanted
    STUB.bags[9001] = 1
    STUB.Fire("BAG_UPDATE_DELAYED")
    STUB.Advance(2)
    check(D:Find(9001).got and printedContains("wishlist: got"), "wishlist: an item in your bags checks itself off")
    check(#shared() == 1 and shared()[1] == 9005, "wishlist: got items aren't shared")
    check(back.check:IsShown() and back.sub:GetText() == "Got it",
        "wishlist: got items are ticked")
    STUB.worn[8] = 9005
    STUB.Fire("PLAYER_EQUIPMENT_CHANGED", 8)
    STUB.Advance(2)
    check(D:Find(9005).got, "wishlist: equipping it counts too")
    check(Sync:Store("wish")[Sync:Me()].ids == nil and #shared() == 0, "wishlist: nothing left to share")
    D:SetGot(9001, false)
    check(not D:Find(9001).got and shared()[1] == 9001, "wishlist: marked not got again")
    STUB.bags[9001] = nil

    -- adding something you already have arrives checked off
    STUB.bags[9100] = 1
    D:AddLink(STUB.Link(9100, "Already Mine"))
    check(D:Find(9100).got and D:Find(9100).slot == 1, "wishlist: something you have already is checked off")
    D:Remove(9100)
    check(not D:Find(9100) and slotB(1).name:GetText() == "Head", "wishlist: removed")
    STUB.Script(back, "OnEnter")
    check(GameTooltip.link and GameTooltip.link:find("Hitem:9001", 1, true), "wishlist: hovering an item shows its tooltip")

    -- other people's lists arrive and are checked
    local def = Sync.collections.wish
    local function try(r) return Sync:Apply(def, r, true) end
    check(try({ id = "Raider03-Realm", author = "Raider03-Realm", by = "Raider03-Realm", rev = 10, t = 1, ids = ns.Crafting.Pack({ 9003, 9006 }) }),
        "wishlist: a guildie's list is accepted")
    check(#D:WantedBy("Raider03-Realm") == 2 and D:WantedBy("Raider03-Realm")[2] == 9006, "wishlist: and read back")
    check(not try({ id = "Raider03-Realm", author = "Raider03-Realm", by = "Someone-Realm", rev = 11, t = 1, ids = "AAAA" }),
        "wishlist: nobody writes another player's list")
    check(not try({ id = "Raider04-Realm", author = "Raider04-Realm", by = "Raider04-Realm", rev = 11, t = 1, ids = "AAA" }),
        "wishlist: malformed lists are refused")
    check(not try({ id = "Raider04-Realm", author = "Raider04-Realm", by = "Raider04-Realm", rev = 11, t = 1, ids = ("AAAA"):rep(D.MAX + 1) }),
        "wishlist: over-long lists are refused")

    -- lists from before the sheet get slots (or lose what has none)
    local list = D:Mine()
    table.insert(list, { id = 9006, link = STUB.Link(9006, "Belt"), t = 1 })
    table.insert(list, { id = 9050, link = STUB.Link(9050, "Linen Cloth"), t = 1 })
    D:Mine()
    check(D:Find(9006) and D:Find(9006).slot == 6 and not D:Find(9050), "wishlist: older lists move into slots")

    -- up to three wishlists, made from the Wishlists menu: each its own sheet;
    -- the guild sees what we want on any of them
    local first = #D:Mine()
    local showMenu, menu = ns.UI.ShowMenu, nil
    ns.UI.ShowMenu = function(_, entries) menu = entries end
    local function menuText()
        local t = {}
        for _, e in ipairs(menu) do t[#t + 1] = e.text end
        return table.concat(t, ",")
    end
    local function pick(text)
        for _, e in ipairs(menu) do
            if e.text == text then
                menu = nil
                if e.func then e.func() end
                return true
            end
        end
    end
    local function openMenu() menu = nil; STUB.Script(D.setsBtn, "OnClick") end
    openMenu()
    check(#D:Data().sets == 1 and menuText() == "Wishlists,> Wishlist 1,New wishlist,Rename this one...",
        "wishlist: one list until we make another (no delete for the last)")
    STUB.Script(sideRow("Head"), "OnClick")
    openMenu()
    pick("New wishlist")
    check(#D:Data().sets == 2 and D:Data().cur == 2 and #D:Mine() == 0 and D.title:GetText() == "Wishlist 2"
        and sideRow("Wishlist 2") and sideRow("Wishlist 2").sel:IsShown() and not sideRow("Wishlist 1")
        and D.doll:IsShown() and slotB(15).name:GetText() == "Back", "wishlist: New makes a second, empty, on the sheet")
    D:AddLink(STUB.Link(9007, "Fiery Cloak"))
    check(D:Find(9007) and D:Find(9007).slot == 15 and slotB(15).name:GetText():find("Fiery Cloak", 1, true)
        and sideRow("Wishlist 2") ~= nil, "wishlist: its own items")
    -- item tooltips: the game's "Currently equipped" comparison only with Shift
    local cloak = slotB(15)
    STUB.hover = cloak
    STUB.Script(cloak, "OnEnter")
    check(GameTooltip.shown and GameTooltip.link:find("Fiery Cloak", 1, true) and not ShoppingTooltip1:IsShown(),
        "item tooltips: no comparison without Shift")
    STUB.shift = true
    STUB.Fire("MODIFIER_STATE_CHANGED", "LSHIFT", 1)
    check(GameTooltip.shown and ShoppingTooltip1:IsShown(), "item tooltips: Shift shows what's equipped")
    STUB.shift = false
    STUB.Fire("MODIFIER_STATE_CHANGED", "LSHIFT", 0)
    check(GameTooltip.shown and not ShoppingTooltip1:IsShown(), "item tooltips: letting go hides it again")
    GameTooltip:AddLine("still here")
    STUB.Fire("MODIFIER_STATE_CHANGED", "LCTRL", 1)
    check(not ShoppingTooltip1:IsShown() and GameTooltip.lines[#GameTooltip.lines] == "still here", "item tooltips: other keys leave it")
    GameTooltip:SetOwner(CreateFrame("Frame"), "ANCHOR_RIGHT")
    GameTooltip:SetHyperlink(STUB.Link(9007, "Fiery Cloak"))
    check(ShoppingTooltip1:IsShown(), "item tooltips: the game's own tooltips are left alone")
    GameTooltip:Hide()
    STUB.hover = nil
    local wanted = {}
    for _, id in ipairs(D:WantedBy(Sync:Me())) do wanted[id] = true end
    check(wanted[9007] and wanted[9001], "wishlist: the guild sees what we want on all of them")
    -- rename
    local compose, saveName = ns.UI.Compose, nil
    ns.UI.Compose = function(opts, fn) saveName = fn end
    openMenu()
    pick("Rename this one...")
    ns.UI.Compose = compose
    saveName("Healing set")
    openMenu()
    check(sideRow("Healing set") and D.title:GetText() == "Healing set" and D:Data().cur == 2
        and menuText() == "Wishlists,   Wishlist 1,> Healing set,New wishlist,Rename this one...,Delete this one", "wishlist: the menu renames one")
    saveName("")
    check(sideRow("Wishlist 2") ~= nil, "wishlist: an empty name goes back to the default")
    -- switch
    pick("   Wishlist 1")
    check(D:Data().cur == 1 and #D:Mine() == first and sideRow("Wishlist 1"), "wishlist: the menu switches lists")
    -- a third, and no more
    openMenu()
    pick("New wishlist")
    openMenu()
    check(#D:Data().sets == 3 and D:Data().cur == 3 and not menuText():find("New wishlist", 1, true), "wishlist: three at most")
    check(not D:NewSet() and #D:Data().sets == 3, "wishlist: no fourth")
    -- got on one list counts everywhere it's on
    D:AddLink(STUB.Link(9001, "Cape of the Wanderer", "0070dd"))
    local times = 0
    for _, id in ipairs(D:WantedBy(Sync:Me())) do if id == 9001 then times = times + 1 end end
    check(times == 1, "wishlist: an item on two lists is shared once")
    STUB.bags[9001] = 1
    STUB.printed = {}
    D:CheckOwned()
    local saidOnce = 0
    for _, m in ipairs(STUB.printed) do if m:find("wishlist: got", 1, true) then saidOnce = saidOnce + 1 end end
    check(D:Find(9001).got and D:Data().sets[1].items[1].got and saidOnce == 1, "wishlist: getting it ticks every list, said once")
    STUB.bags[9001] = nil
    -- delete (asks first), never the last
    openMenu()
    pick("Delete this one")
    check(#D:Data().sets == 3 and menuText() == "Delete Wishlist 3?,Sure? Delete it,Keep it", "wishlist: delete asks first")
    pick("Keep it")
    check(#D:Data().sets == 3, "wishlist: Keep it keeps it")
    openMenu()
    pick("Delete this one")
    pick("Sure? Delete it")
    check(#D:Data().sets == 2 and D:Data().cur == 2 and D:Find(9007), "wishlist: deleted, on to the one before")
    wanted = {}
    for _, id in ipairs(D:WantedBy(Sync:Me())) do wanted[id] = true end
    check(wanted[9007], "wishlist: what we still want on the others stays shared")
    openMenu()
    pick("Delete this one")
    pick("Sure? Delete it")
    check(#D:Data().sets == 1 and D:Data().cur == 1 and #D:Mine() == first, "wishlist: back to the first, as it was")
    wanted = {}
    for _, id in ipairs(D:WantedBy(Sync:Me())) do wanted[id] = true end
    check(not wanted[9007], "wishlist: a deleted list's items stop being shared")
    D:DeleteSet(1)
    check(#D:Data().sets == 1 and #D:Mine() == first, "wishlist: never the last one")
    -- deleting one before the one we're on keeps us on it
    local orig = D:Data().sets[1]
    D:NewSet()
    D:AddLink(STUB.Link(9007, "Fiery Cloak"))
    D:NewSet()
    D:UseSet(2)
    D:DeleteSet(1)
    check(#D:Data().sets == 2 and D:Data().cur == 1 and D:Find(9007), "wishlist: deleting an earlier one keeps ours")
    D:Data().sets = { orig }
    D:Data().cur = 1
    D:Publish()
    check(#D:Mine() == first, "wishlist: the first is untouched")
    ns.UI.ShowMenu = showMenu
    -- an old single list becomes the first
    local key = UnitGUID("player") or ns.PlayerName()
    local saved = ns.db.wishlist[key]
    ns.db.wishlist[key] = { { id = 9006, link = STUB.Link(9006, "Belt"), t = 1, slot = 6 } }
    check(#D:Data().sets == 1 and D:Data().cur == 1 and D:Mine()[1].id == 9006, "wishlist: an older list becomes Wishlist 1")
    ns.db.wishlist[key] = saved

    -- per character
    local oldGuid = STUB.guid
    STUB.guid = "Player-1-ALT"
    check(#D:Mine() == 0, "wishlist: each character has its own list")
    STUB.guid = oldGuid
end

-- LFG: groups and who's looking --------------------------------------------------------------
do
    local DG, Sync = ns.Dungeons, ns.Sync
    local me = Sync:Me()
    local level = 24
    UnitLevel = function(u) if u == "player" then return level end end
    C_Texture = { GetAtlasInfo = function(name)
        if name:find("^groupfinder%-icon%-role%-large%-") then return { file = 1, width = 64, height = 64 } end
    end }
    ForeverDungeonJournal_NS = nil -- the built-in list of dungeons

    ns.Editor:ShowTab("lfg")
    local you, dungeons, groups, lookingC = DG.you, DG.dungeons, DG.groups, DG.looking
    local function drow(name)
        for _, r in ipairs(dungeons.rows) do if r:IsShown() and r.name:GetText() == name then return r end end
    end
    check(DG.title == nil and DG.meta == nil and dungeons.rows[1].name:GetText() == "Hall of Thanes"
        and dungeons.rows[1].level:GetText() == "13-20" and dungeons.rows[1].box:IsShown(), "lfg: the dungeons by level, each with a tick box")
    -- in our level range or not
    local fits, far = drow("The Stockade"), drow("Scarlet Monastery: Library")
    local bfd = drow("Blackfathom Deeps")
    check(bfd and bfd.level:GetText() == "22-32", "lfg: Blackfathom Deeps shows 22-32, not the journal's open-ended 22+")
    ForeverDungeonJournal_NS = { DB = { ["Blackfathom Deeps"] = { level = "22+" }, ["The Stockade"] = { level = "24-32" },
        ["Cozy Sleeping Bag"] = { level = "14+", questChainPage = true } } }
    local fixed, bag
    for _, d in ipairs(DG:List()) do
        if d.name == "Blackfathom Deeps" then fixed = d end
        if d.name == "Cozy Sleeping Bag" then bag = d end
    end
    ForeverDungeonJournal_NS = nil
    check(#DG:List() > 0 and not bag, "lfg: the journal's quest-chain pages (Cozy Sleeping Bag) aren't dungeons")
    check(fixed and fixed.level == "22-32" and fixed.min == 22 and fixed.max == 32, "lfg: the journal's 22+ is shown as 22-32 too")
    check(fits.name.__textColor[1] == ns.UI.TEXT[1] and fits.name.__textColor[1] > far.name.__textColor[1] + 0.25
        and far.name.__textColor[1] < 0.6, "lfg: dungeons in our level range stand out")
    -- the level ranges line up on the right; Survival Hunter art behind the list
    local r1 = STUB.rect(dungeons.rows[1].level)
    local r2 = STUB.rect(dungeons.rows[7].level)
    local _, _, lw = STUB.rect(dungeons.rows[1].level)
    check(near(r1, r2) and dungeons.rows[1].level.__justifyH == "RIGHT" and lw == 40, "lfg: level ranges in one right-aligned column")
    check(dungeons.tex and dungeons.tex[1]:IsShown() and dungeons.tex[1].__texture == "Interface\\TalentFrame\\HunterBeastMastery-TopLeft"
        and near(dungeons.tex[1]:GetAlpha(), ns.Art.CARD_ALPHA), "lfg: Beast Mastery Hunter art behind the dungeon list")
    -- you: role buttons with the game's role icons
    local roles = {}
    for i, b in ipairs(you.roles) do roles[i] = b.label:GetText() end
    check(table.concat(roles, ",") == "Tank,Heals,DPS" and you.roles[1].icon.__atlas == "groupfinder-icon-role-large-tank"
        and you.roles[2].icon.__atlas == "groupfinder-icon-role-large-heal" and you.roles[3].icon.__atlas == "groupfinder-icon-role-large-dps"
        and you.meta:GetText() == "Not looking" and not you.stop:IsShown(), "lfg: you, with Tank, Heals and DPS")
    -- roles: from our profile (main role and off spec) until we pick; any of the three, at least one
    ns.db.lookRole = nil
    local content = ns.Profiles:Mine().content
    local savedRole, savedOff = content.role, content.off
    content.role, content.off = "H", "D"
    check(DG:Role() == "HD", "lfg: our roles start as our main role and off spec")
    ns.db.lookRole = "D"
    DG:Refresh()
    STUB.Script(you.roles[1], "OnClick") -- Tank on
    check(DG:Role() == "TD" and you.roles[1].selected and you.roles[3].selected and not you.roles[2].selected,
        "lfg: more than one role")
    STUB.Script(you.roles[3], "OnClick") -- DPS off
    check(DG:Role() == "T", "lfg: a role clicked again comes off")
    STUB.Script(you.roles[1], "OnClick") -- 0.16: the last one comes off too
    check(DG:Role() == "", "lfg: the last role can come off too")
    STUB.Script(you.roles[1], "OnClick") -- Tank back on
    STUB.Script(you.roles[2], "OnClick") -- Heals on: TH
    content.role, content.off = savedRole, savedOff
    local pickB = { key = "TH" }

    -- tick a dungeon: looking
    STUB.Script(fits.box, "OnClick")
    local rec = Sync:Store("lfd")[me]
    check(rec and rec.list == "The Stockade" and rec.role == pickB.key and fits.box.mark:IsShown()
        and you.stop:IsShown() and not you.meta:IsShown() and dungeons.meta:GetText() == "Looking",
        "lfg: ticking a dungeon puts us down for it")
    STUB.Script(drow("The Deadmines"), "OnClick")
    check(Sync:Store("lfd")[me].list == "The Stockade,The Deadmines" and drow("The Deadmines").box.mark:IsShown(),
        "lfg: clicking a dungeon's name ticks it too (more than one at once)")
    STUB.Script(drow("Gnomeregan"), "OnClick")
    STUB.Script(drow("Gnomeregan"), "OnClick")
    check(Sync:Store("lfd")[me].list == "The Stockade,The Deadmines" and not drow("Gnomeregan").box.mark:IsShown(),
        "lfg: clicking it again unticks it")
    -- a note
    you.note:SetText("LF tank, have quests")
    STUB.Script(you.note, "OnEnterPressed")
    check(Sync:Store("lfd")[me].note == "LF tank, have quests" or Sync:Store("lfd")[me].note == "LF tank have quests",
        "lfg: our note is shared")
    local l1 = lookingC.rows[1]
    check(l1:IsShown() and l1.item.name == me and l1.roles[1].__atlas == DG.ROLE_ATLAS.TANK[1]
        and l1.roles[2].__atlas == DG.ROLE_ATLAS.HEALER[1] and l1.roles[2]:IsShown() and l1.roles[1]:GetAlpha() == 1
        and l1.roles[3]:IsShown() and l1.roles[3]:GetAlpha() == DG.ROLE_OFF_ALPHA -- 0.16: all three in place, DPS greyed
        and l1.sub:GetText():find("The Stockade, The Deadmines", 1, true) and l1.sub:GetText():find("have quests", 1, true)
        and l1.right:GetText() == "online" and l1.right2 == nil, "lfg: we're listed with both roles, dungeons and note (no time left)")

    -- others: those after the same dungeons as us first
    local def = Sync.collections.lfd
    local now = ns.Now()
    local function lrec(name, list, over)
        local r = { id = name, author = name, by = name, rev = now, t = now, exp = now + 3600, list = list, role = "H" }
        for k, v in pairs(over or {}) do r[k] = v end
        return r
    end
    Sync:Apply(def, lrec("Raider05-Realm", "Ragefire Chasm"), true)
    Sync:Apply(def, lrec("Raider06-Realm", "Wailing Caverns,The Deadmines", { role = "T" }), true)
    DG:Refresh()
    check(lookingC.rows[2].item.name == "Raider06-Realm" and lookingC.rows[3].item.name == "Raider05-Realm"
        and lookingC.rows[2].sub:GetText():find(ns.UI.AccentCode() .. "The Deadmines|r", 1, true) and ns.UI.AccentCode() == "|cffffd100", "lfg: the ones after our dungeons come first, those marked")
    check(drow("The Deadmines").count == nil, "lfg: no counts beside the dungeons")
    check(not Sync:Apply(def, lrec("Raider07-Realm", "X", { note = ("n"):rep(41) }), true)
        and not Sync:Apply(def, lrec("Raider07-Realm", "X", { note = "a|cffff0000b" }), true)
        and not Sync:Apply(def, lrec("Raider07-Realm", "X", { by = "Someone-Realm" }), true)
        and not Sync:Apply(def, lrec("Raider07-Realm", "X", { exp = now + 9 * 3600 }), true)
        and not Sync:Apply(def, lrec("Raider07-Realm", "A|B"), true) and not Sync:Apply(def, lrec("Raider07-Realm", "X", { role = "Q" }), true),
        "lfg: odd records are refused")

    -- groups as tiles
    ns.Social:PostGroup("SFK run", "a healer", "")
    DG:Refresh()
    local t1 = groups.tiles[1]
    check(t1:IsShown() and t1.what:GetText() == "SFK run" and t1.who:GetText():find("needs a healer", 1, true)
        and t1.slots[1]:IsShown() and t1.slots[1].__w == DG.SLOT and t1.slots[2]:IsShown() and t1.slots[2].__w == 10 -- 0.16: role icon, then empty-slot dots
        and t1.join.label:GetText() == "Manage" and t1.edge:IsShown(), "lfg: a group as a tile (ours: Manage)")
    local entries
    local show = ns.UI.ShowMenu
    ns.UI.ShowMenu = function(_, e) entries = e end
    STUB.Script(t1.join, "OnClick")
    ns.UI.ShowMenu = show
    check(entries and entries[#entries].text == "Close my group", "lfg: Manage has the group finder's menu")
    -- someone else's: Join
    local lfg = Sync.collections.lfg
    Sync:Apply(lfg, { id = "g-1", author = "Raider05-Realm", by = "Raider05-Realm", rev = now, t = now, what = "Deadmines",
        exp = now + 1800, size = 2, max = 5 }, true)
    DG:Refresh()
    local other
    for _, t in ipairs(groups.tiles) do if t:IsShown() and t.item.id == "g-1" then other = t end end
    check(other and other.join.label:GetText() == "Join" and not other.edge:IsShown() and other.left:GetText() == "30m left",
        "lfg: someone else's group has Join")
    STUB.Script(other.join, "OnClick")
    check(ns.Social.requested["g-1"] and other.join.label:GetText() == "Requested" and not other.join:IsEnabled(),
        "lfg: Join asks to join")

    ns.Social:Remove("lfg", ns.Social:MyGroup())
    local prefill
    local compose = ns.UI.Compose
    ns.UI.Compose = function(opts) prefill = opts.text1 end
    STUB.Script(DG.groups.quiet.post, "OnClick") -- 0.16: on the empty Groups card
    ns.UI.Compose = compose
    check(prefill == "", "lfg: Post a group opens the group finder's dialog")
    local _, pgT = STUB.rect(DG.page)
    local _, gT = STUB.rect(DG.groups)
    local _, yT = STUB.rect(DG.you)
    check(DG.postBtn == nil and DG.groups.quiet.post.label:GetText() == "Post a group" and near(pgT - gT, 30)
        and near(pgT - yT, 30), "lfg: no title bar: both columns start at the top, Post a group on the empty Groups card")

    -- stop, and running out
    STUB.Script(you.stop, "OnClick")
    check(DG:MyLooking() == nil and Sync:Store("lfd")[me].deleted and not you.stop:IsShown(), "lfg: Stop looking")
    STUB.Advance(3601)
    check(#DG:LookingFor("Ragefire Chasm") == 0, "lfg: others drop off when their time runs out")
    -- without the large role icons: the classic round ones
    C_Texture = nil
    local tex = CreateFrame("Frame"):CreateTexture()
    DG.RoleIcon(tex, "T")
    check(tex.__texture == "Interface\\LFGFrame\\UI-LFG-ICON-PORTRAITROLES", "lfg: the classic role icons when there are no large ones")
    UnitLevel = nil
end

-- Gear: what everyone wears, profiles' Character card, Inspect --------------------------
do
    local Gear, P, D, UI = ns.Gear, ns.Profiles, ns.Wishlist, ns.UI
    local Sync = ns.Sync
    local me = Sync:Me()
    STUB.worn = {}
    local NAMES = { [5001] = "Helm of Testing", [5016] = "Sword of Testing", [5005] = "Robe of Testing" }
    C_Item.GetItemInfo = function(id)
        if NAMES[id] then return NAMES[id], STUB.Link(id, NAMES[id], "1eff00") end
    end
    STUB.equip[5001], STUB.equip[5016], STUB.equip[5005] = "INVTYPE_HEAD", "INVTYPE_WEAPON", "INVTYPE_ROBE"

    -- packing
    local packed = Gear.Pack({ [1] = 5001, [16] = 5016, [19] = 16777215 })
    local back = Gear.Unpack(packed)
    check(#packed == 76 and back[1] == 5001 and back[16] == 5016 and back[19] == 16777215 and back[2] == nil,
        "gear: 19 slots, 4 characters each, empty slots stay empty")

    -- shared a little after a gear change, once it settles
    STUB.worn = { [1] = 5001, [16] = 5016 }
    STUB.Fire("PLAYER_EQUIPMENT_CHANGED", 1)
    STUB.Advance(10)
    STUB.worn[5] = 5005
    STUB.Fire("PLAYER_EQUIPMENT_CHANGED", 5)
    STUB.Advance(25)
    local mine = Gear:Record(me)
    check(mine and Gear.Unpack(mine.items)[5] ~= 5005, "gear: not shared while gear is still changing")
    STUB.Advance(10)
    mine = Gear:Record(me)
    local ids = Gear.Unpack(mine.items)
    check(ids[1] == 5001 and ids[16] == 5016 and ids[5] == 5005 and mine.race == 7 and mine.sex == 2 and mine.id == me,
        "gear: our gear, race and sex are shared")
    local rev = mine.rev
    Gear:Publish()
    check(Gear:Record(me).rev == rev, "gear: nothing new, nothing sent")

    -- records from others are checked
    local def = Sync.collections.gear
    local function try(r) return Sync:Apply(def, r, true) end
    local function rec(over)
        local r = { id = "Raider03-Realm", author = "Raider03-Realm", by = "Raider03-Realm", rev = 50, t = ns.Now() - 7200,
            items = Gear.Pack({ [1] = 5001, [5] = 5005 }), race = 1, sex = 3 }
        for k, v in pairs(over or {}) do r[k] = v end
        return r
    end
    check(not try(rec({ by = "Someone-Realm" })), "gear: nobody shares another player's gear")
    check(not try(rec({ items = "AAAA" })), "gear: malformed gear is refused")
    check(not try(rec({ race = 1.5 })) and not try(rec({ sex = 1 })), "gear: odd race or sex is refused")
    check(try(rec()), "gear: a guildie's gear is accepted")
    check(not P:HasAddon("Newbie-Realm"), "gear: (someone we know nothing about)")
    try(rec({ id = "Newbie-Realm", author = "Newbie-Realm", by = "Newbie-Realm", rev = ns.Now() + 300 }))
    check(P:HasAddon("Newbie-Realm"), "gear: sharing gear shows they run the addon")

    -- which character, live or not
    check(Gear:Current({ "Raider03-Realm" }) == "Raider03-Realm" and Gear:Current({ "Newbie-Realm", me }) == me
        and Gear:Current({ "Raider03-Realm", "Newbie-Realm" }) == "Newbie-Realm",
        "gear: the character we're playing, or the one that shared last")
    check(Gear:UnitOf(me) == "player" and Gear:UnitOf("Raider03-Realm") == nil, "gear: only nearby players are drawn live")
    STUB.target = "Raider03"
    check(Gear:UnitOf("Raider03-Realm") == "target", "gear: a targeted guildie is drawn live")
    STUB.target = nil

    -- the profile's Character card
    ns.Editor:ShowTab("profiles")
    P:Open("Raider03-Realm")
    local c = P.charCard
    check(c:IsShown() and P.charFor == "Raider03-Realm", "gear: the card shows their current character")
    local warrior = RAID_CLASS_COLORS[ns.db.guild.players["Raider03-Realm"].class]
    check(c.backdrop.glow:IsShown() and c.backdrop.glow.__vertex[1] == warrior.r and c.backdrop.glow.__vertex[3] == warrior.b
        and not c.backdrop.shadow:IsShown(), "gear: a glow in their class colour; no shadow without a model (0.16)")
    local cl, ct, cw, ch = STUB.rect(c)
    local al, at, aw, ah = STUB.rect(c.backdrop.art)
    local il, it, iw, ih = STUB.rect(c.inspect)
    check(near(al, cl + 8) and near(at, ct - 8) and near(aw, cw - 16) and near(ah, ch - 16)
        and it - ih >= at - ah, "gear: the art fills the card 8px in all round, the Inspect button on it")
    -- out of range: no model (the game can't draw them), their portrait and gear icons instead
    local function mini(slot)
        for _, b in ipairs(c.mini) do if b.slot == slot then return b end end
    end
    check(not c.model:IsShown() and not c.pic:IsShown() and #c.mini == 19 and mini(1):IsShown()
        and mini(1).icon.__texture == 6001 and mini(5).icon.__texture == 6005 and mini(1).border.__color[2] > 0.9
        and mini(2).icon.__texture == "slot-NeckSlot" and mini(2).icon:GetAlpha() < 1,
        "gear: out of range, their gear icons (no portrait)")
    -- laid out like the character pane: two columns either side, the weapons below
    -- like the character pane: left column head to wrists (shirt and tabard too), right hands to trinkets,
    -- the weapons along the bottom between them
    local ml, mt1, mw1 = STUB.rect(mini(1))
    local mr, mtHands, mwid = STUB.rect(mini(10))
    local _, mt2 = STUB.rect(mini(2))
    local _, mtWrist = STUB.rect(mini(9))
    local _, mtTrinket2 = STUB.rect(mini(14))
    local trl = STUB.rect(mini(13))
    local wl_, wt_ = STUB.rect(mini(16))
    local rl_, _, rw_ = STUB.rect(mini(18))
    check(near(ml, cl + 20) and near(mr + mwid, cl + cw - 20) and mw1 == 24 and near(mt1 - mt2, 27) and near(mtHands, mt1)
        and near(trl, mr) and near(mtTrinket2, mtWrist) and near(wt_, mtWrist) and wl_ > ml + 24 + 8 and rl_ + rw_ < mr - 8
        and near((wl_ + rl_ + rw_) / 2, cl + cw / 2), "gear: laid out like the character pane, trinkets on the right")
    check(mini(4).icon.__texture == "slot-ShirtSlot" and mini(19).icon.__texture == "slot-TabardSlot",
        "gear: shirt and tabard slots too")
    -- the middle: their class icon above the weapons (0.16: no small Inspect button; the art or a gear icon opens it)
    local order = { WARRIOR = 1, PALADIN = 2, HUNTER = 3, ROGUE = 4, PRIEST = 5, SHAMAN = 6, MAGE = 7, WARLOCK = 8, DRUID = 9 }
    local classIcon = P.ICONS[order[ns.db.guild.players["Raider03-Realm"].class]][1]
    local cil, cit, ciw, cih = STUB.rect(c.classIcon)
    check(c.classIcon:IsShown() and c.classIcon.icon.__texture == classIcon and c.miniInspect == nil and not c.inspect:IsShown()
        and near(cil + ciw / 2, cl + cw / 2) and cit - cih > wt_,
        "gear: their class icon in the middle, above the weapons")
    STUB.Script(mini(1), "OnEnter")
    check(GameTooltip.link and GameTooltip.link:find("Hitem:5001", 1, true), "gear: hovering a gear icon shows the item")
    -- targeted (in range): the live model in the middle, their gear still around it
    STUB.target = "Raider03"
    P:Refresh()
    check(c.model:IsShown() and c.model.__unit == "target" and not c.pic:IsShown() and mini(1):IsShown()
        and not c.inspect:IsShown() and not c.classIcon:IsShown() and c.backdrop.shadow:IsShown(),
        "gear: in range, their live model in the middle instead of the class icon")
    STUB.target = nil
    P:Refresh()
    check(not c.model:IsShown() and mini(1):IsShown(), "gear: and back to the gear icons out of range")
    check(c.inspect:IsEnabled(), "gear: Inspect is offered")

    -- someone who hasn't shared: their portrait, no Inspect
    P:Open("Raider10-Realm")
    check(P.viewing ~= "Raider03-Realm" and not c.model:IsShown() and c.pic:IsShown() and not c.mini[1]:IsShown()
        and not c.inspect:IsEnabled(),
        "gear: nothing shared, the portrait shows instead")

    -- Inspect
    P:Open("Raider03-Realm")
    STUB.Script(c.open, "OnClick")
    local w = Gear.window
    local function slotB(id)
        for _, b in ipairs(w.sheet.slots) do if b.slot.id == id then return b end end
    end
    C_Item.GetItemInfo = function(id)
        if NAMES[id] then return NAMES[id], ("|cnIQ3:|Hitem:%d::::::::60:::::|h[%s]|h|r"):format(id, NAMES[id]) end
    end
    Gear:RefreshWindow()
    check(slotB(1).name:GetText():find("|cff0070dd", 1, true) and near(slotB(1).border.__color[3], 0xdd / 255, 0.01),
        "gear: names and borders take the item's rarity colour")
    check(ns.Loot.Quality("|cnIQ4:|Hitem:1::::|h[x]|h|r") == 4, "loot: newer links' quality is read")
    check(w and w:IsShown() and w.title:GetText() == "Raider03" and w.when:GetText() == "Updated 2h ago"
        and slotB(1).name:GetText():find("Helm of Testing", 1, true) and slotB(5).name:GetText():find("Robe of Testing", 1, true)
        and slotB(16).name:GetText() == "Main Hand", "gear: Inspect shows their gear on the character sheet")
    local found = false
    for _, n in ipairs(UISpecialFrames) do if n == "PogRaidInspect" then found = true end end
    check(found and w:GetFrameStrata() ~= "HIGH", "gear: Escape closes it, and it sits above the main window")
    local cls = ns.db.guild.players["Raider03-Realm"].class
    local il = STUB.rect(w.info)
    local wl = STUB.rect(w)
    check(w.metal and w.title == w.metal.title and w.close == w.metal.close and w.metal.portrait.icon.__texture == Gear.CLASS_CIRCLES
        and w.metal.portrait.icon.__coord[1] == CLASS_ICON_TCOORDS[cls][1] and w.metal.portrait.icon.__coord[3] == CLASS_ICON_TCOORDS[cls][3]
        and near(il, wl + ns.UI.PORTRAIT_CLEAR), "gear: Inspect wears the metal frame: their name in the strip, their class in the ring")
    local entries
    local show = UI.ShowMenu
    UI.ShowMenu = function(_, e) entries = e end
    STUB.Script(slotB(1), "OnClick", "LeftButton")
    UI.ShowMenu = show
    check(entries and entries[2].text == "Add to my wishlist", "gear: an item offers the wishlist")
    entries[2].func()
    check(D:Find(5001) and D:Find(5001).slot == 1, "gear: and adds it")
    UI.ShowMenu = function(_, e) entries = e end
    STUB.Script(slotB(1), "OnClick", "LeftButton")
    UI.ShowMenu = show
    check(entries[2].disabled and entries[2].text == "On your wishlist", "gear: already on it")
    D:Remove(5001)

    -- the game's dressing room art for their class, when the client has it
    C_Texture = { GetAtlasInfo = function(name)
        if name == "dressingroom-background-" .. ns.db.guild.players["Raider03-Realm"].class:lower() then
            return { file = 4242, width = 400, height = 600, leftTexCoord = 0, rightTexCoord = 1, topTexCoord = 0, bottomTexCoord = 1 }
        end
    end }
    Gear:RefreshWindow()
    local bd = w.backdrop
    local mw_, mh_ = w.artArea:GetWidth(), w.artArea:GetHeight()
    local wl, wt, ww, wh = STUB.rect(w)
    local al_, at_, aw_, ah_ = STUB.rect(bd.art)
    check(w.sheet.backdrop == nil and al_ == wl + 1 and at_ == wt - 36 and aw_ == ww - 2 and at_ - ah_ == wt - wh + 1,
        "gear: the backdrop fills the window under the title band")
    check(bd.art:IsShown() and bd.art.__texture == 4242 and not bd.glow:IsShown(), "gear: the class's dressing room art when there is some")
    local cut = (1 - (400 / 600) / (mw_ / mh_)) / 2
    local tc = bd.art.__coord
    check(near(tc[1], 0) and near(tc[2], 1) and near(tc[3], cut, 1e-4) and near(tc[4], 1 - cut, 1e-4),
        "gear: the art is cropped to the model's shape, not stretched")
    C_Texture = nil
    Gear:RefreshWindow()
    check(not bd.art:IsShown() and bd.glow:IsShown(), "gear: else the glow")

    -- their new gear arrives while the window is open
    Sync:Apply(def, rec({ rev = 60, items = Gear.Pack({ [16] = 5016 }) }))
    check(slotB(16).name:GetText():find("Sword of Testing", 1, true) and slotB(1).name:GetText() == "Head",
        "gear: the window follows their latest gear")

    -- our own: live
    Gear:Inspect(me)
    check(w.when:GetText() == "" and slotB(5).name:GetText():find("Robe of Testing", 1, true)
        and w.sheet.model.__unit == "player", "gear: our own window shows what we wear now")
    STUB.worn[5] = nil
    STUB.Fire("PLAYER_EQUIPMENT_CHANGED", 5)
    check(slotB(5).name:GetText() == "Chest", "gear: and follows our gear changes")
    w:Hide()
    STUB.worn = {}

end

-- Art gallery (/pog art) -----------------------------------------------------------------
do
    local Art = ns.Art
    local L = Art.layout
    local files = { ["Interface\\TalentFrame\\WarriorArms-TopLeft"] = 1, ["Interface\\TalentFrame\\MageFire-TopLeft.blp"] = 2,
        ["Interface\\Glues\\LoadingScreens\\LoadScreenDeadmines"] = 3 }
    GetFileIDFromPath = function(p) return files[p] end
    C_Texture = { GetAtlasInfo = function(name)
        if name == "dressingroom-background-mage" then return { file = 9, width = 400, height = 600 } end
    end }

    SlashCmdList.POGRAID("art")
    local f = Art.frame
    local grid = f.grid
    check(f and f:IsShown() and f.title:GetText() == "Art gallery" and f.list.rows[1].name:GetText() == "Talent trees",
        "art: /pog art opens the gallery on the talent trees")
    check(f.list.rows[1].count:GetText() == "2" and f.meta:GetText() == "2 of 27 in this client"
        and grid.tiles[1]:IsShown() and grid.tiles[2]:IsShown() and not grid.tiles[3]:IsShown(),
        "art: only what this client has is shown")
    local t1 = grid.tiles[1]
    check(t1.label:GetText() == "Warrior: Arms" and grid.tiles[2].label:GetText() == "Mage: Fire"
        and t1.img.tex[1].__texture == "Interface\\TalentFrame\\WarriorArms-TopLeft"
        and t1.img.tex[4].__texture == "Interface\\TalentFrame\\WarriorArms-BottomRight", "art: the classic talent art, four pieces")
    -- the four pieces fit the tile, centred, in their 256+64 by 256+128 shape
    local il, it, iw, ih = STUB.rect(t1.img)
    local l1, t_1, w1, h1 = STUB.rect(t1.img.tex[1])
    local l4, t4, w4, h4 = STUB.rect(t1.img.tex[4])
    local s = math.min(L.TILE_W / 296, L.IMG_H / 332)
    check(near(h1, 256 * s) and near(w1, 256 * s) and near(t_1, it) and near((l1 - il) * 2 + 296 * s, L.TILE_W)
        and near(l4 + w4, l1 + 296 * s) and near(t4 - h4, it - 332 * s) and near(t1.img.tex[4].__coord[2], 40 / 64)
        and near(t1.img.tex[4].__coord[4], 76 / 128), "art: talent pictures fit the tile, centred, without their dark padding")
    -- tiles on an even grid filling the space
    local fl, ft, fw = STUB.rect(f)
    local a1 = STUB.rect(grid.tiles[1])
    local a3, _, w3 = STUB.rect(grid.tiles[3])
    local _, b4 = STUB.rect(grid.tiles[4])
    check(near(a1, fl + L.GRID_X) and near(a3 + w3, fl + L.GRID_X + 2 * (L.TILE_W + 10) + L.TILE_W) and a3 + w3 <= fl + fw - 12
        and near(ft - b4, 36 + 12 + L.PITCH), "art: tiles on an even grid")

    -- other kinds
    STUB.Script(f.list.rows[3], "OnClick")
    check(f.list.rows[3].name:GetText() == "Dressing rooms" and grid.tiles[1].label:GetText() == "Mage (class)"
        and grid.tiles[1].img.tex[1].__atlas == "dressingroom-background-mage" and not grid.tiles[2]:IsShown(),
        "art: dressing room art (atlases)")
    STUB.Script(f.list.rows[2], "OnClick")
    check(grid.empty:IsShown() and not grid.tiles[1]:IsShown() and f.list.rows[2].count:GetText() == "0",
        "art: a category with nothing in this client says so")
    STUB.Script(f.list.rows[4], "OnClick")
    check(grid.tiles[1].label:GetText() == "The Deadmines"
        and grid.tiles[1].img.tex[1].__texture == "Interface\\Glues\\LoadingScreens\\LoadScreenDeadmines", "art: loading screens")

    -- one big
    STUB.Script(grid.tiles[1], "OnClick")
    check(f.big:IsShown() and f.big.name:GetText() == "The Deadmines"
        and f.big.img.tex[1].__texture == "Interface\\Glues\\LoadingScreens\\LoadScreenDeadmines", "art: click a picture to see it big")
    STUB.Script(f.big.back, "OnClick")
    check(not f.big:IsShown(), "art: Back returns to the grid")
    local found = false
    for _, n in ipairs(UISpecialFrames) do if n == "PogRaidArt" then found = true end end
    check(found, "art: Escape closes it")
    SlashCmdList.POGRAID("art")
    check(not f:IsShown(), "art: /pog art again closes it")

    -- pages; and a client that can't say what it has shows everything
    Art.cats = nil
    GetFileIDFromPath, C_Texture = nil, nil
    SlashCmdList.POGRAID("art")
    STUB.Script(f.list.rows[1], "OnClick")
    check(f.meta:GetText() == "27 of 27 in this client" and grid.pageText:GetText() == "1 / 3" and not grid.prev:IsEnabled(),
        "art: nine to a page")
    STUB.Script(grid.next, "OnClick")
    check(grid.pageText:GetText() == "2 / 3" and grid.tiles[1].label:GetText() == "Rogue: Assassination", "art: next page")
    STUB.Script(grid, "OnMouseWheel", -1)
    check(grid.pageText:GetText() == "3 / 3" and not grid.next:IsEnabled(), "art: the mouse wheel turns pages too")
    STUB.Script(grid, "OnMouseWheel", -1)
    check(grid.pageText:GetText() == "3 / 3" and grid.tiles[1]:IsShown(), "art: and stops at the last page")
    f:Hide()

    -- the dungeon journal's own pictures, as the client lists them
    Art.cats = nil
    EJ_GetNumTiers = function() return 2 end
    local tier = 1
    EJ_GetCurrentTier = function() return tier end
    EJ_SelectTier = function(t) tier = t end
    local inst = { [1] = { [false] = { 101, 102 }, [true] = { 201 } }, [2] = { [false] = { 101 } } }
    EJ_GetInstanceByIndex = function(i, raid) return (inst[tier][raid] or {})[i] end
    local info = { [101] = { "The Deadmines", 5001, 5002 }, [102] = { "Wailing Caverns", 5003, nil }, [201] = { "Molten Core", 5004, 5005 } }
    EJ_GetInstanceInfo = function(id) local x = info[id] return x[1], "desc", x[2], 0, x[3] end
    SlashCmdList.POGRAID("art")
    local names = {}
    local jrow
    for i, r in ipairs(f.list.rows) do names[i] = r.name:GetText() if r.name:GetText() == "Dungeon journal" then jrow = r end end
    check(table.concat(names, ",") == "Talent trees,Talents (modern),Dressing rooms,Dungeons,Raids,World and PvP,Dungeon journal,Faction crests,Stationery and parchment",
        "art: new categories: dungeon journal, faction crests, stationery and parchment")
    STUB.Script(jrow, "OnClick")
    local jt = {}
    for _, t in ipairs(grid.tiles) do if t:IsShown() then jt[#jt + 1] = t.label:GetText() end end
    check(table.concat(jt, ",") == "The Deadmines,The Deadmines (lore),Wailing Caverns,Molten Core,Molten Core (lore)"
        and grid.tiles[1].img.tex[1].__texture == 5001 and tier == 1, "art: the journal's pictures, each once (and its tier put back)")

    -- try your own: a file ID, shown big and usable on a page
    STUB.Script(grid.tiles[1], "OnClick")
    STUB.Script(f.big.back, "OnClick")
    f.list.own:SetText("12345")
    STUB.Script(f.list.own, "OnEnterPressed")
    check(f.big:IsShown() and f.big.name:GetText() == "12345" and f.big.img.tex[1].__texture == 12345 and f.list.ownNote:GetText() == "",
        "art: Try your own shows a file ID big")
    local useRoster
    for _, b in ipairs(f.big.uses) do if b.key == "roster" then useRoster = b end end
    STUB.Script(useRoster, "OnClick")
    check(ns.db.art.roster[1] == "Custom" and ns.db.art.roster[2] == "12345" and ns.Roster.poolArt.card.tex[1].__texture == 12345
        and useRoster.selected, "art: and Use on puts it on the page (kept for next time)")
    check(Art.PickFor("roster").path == 12345, "art: a custom pick is found again")
    -- a path the client doesn't have
    GetFileIDFromPath = function() return nil end
    STUB.Script(f.big.back, "OnClick")
    f.list.own:SetText("Interface/Nothing/Here")
    STUB.Script(f.list.own, "OnEnterPressed")
    check(f.list.ownNote:GetText() == "Not in this client." and not f.big:IsShown(), "art: a missing file says so")
    f.list.own:SetText("777")
    STUB.Script(f.list.own, "OnEnterPressed")
    check(f.big:IsShown() and f.big.img.tex[1].__texture == 777, "art: a file ID works even when paths can't be looked up")
    STUB.Script(f.big.back, "OnClick")
    check(Art.Custom("Interface/Glues/Foo").path == "Interface\\Glues\\Foo", "art: slashes either way")
    GetFileIDFromPath = nil
    ns.db.art = nil
    ns.Roster.poolArt:Show(Art.PickFor("roster"))
    EJ_GetNumTiers, EJ_GetCurrentTier, EJ_SelectTier, EJ_GetInstanceByIndex, EJ_GetInstanceInfo = nil, nil, nil, nil, nil
    Art.cats = nil
    f:Hide()
end

-- Talent tree art helpers (Art.lua) -------------------------------------------------------
do
    local Art = ns.Art
    local function wipeCache() for k in pairs(Art.treeCache) do Art.treeCache[k] = nil end end
    local trees = Art.Trees("MAGE")
    check(#trees == 3 and trees[2][1] == "MageFire" and trees[2][2] == "Fire" and Art.Trees("NOPE") == nil,
        "talents: each class's three trees")
    wipeCache()
    GetFileIDFromPath = function(p) return p:find("TalentFrame", 1, true) and 1 or nil end
    local art = Art.TreeArt("MAGE", 2)
    check(art and art.kind == "quad" and art.base == "Interface\\TalentFrame\\MageFire-", "talents: the classic art when the client has it")
    -- covering an area keeps the shape: the pieces add up to it, cropped top and bottom
    local f = CreateFrame("Frame", nil, UIParent)
    f:SetPoint("TOPLEFT", 0, 0)
    f:SetSize(604, 600)
    Art.Cover(f, art, 604, 600)
    local _, _, w1, h1 = STUB.rect(f.tex[1])
    local _, _, w2 = STUB.rect(f.tex[2])
    local _, _, _, h3 = STUB.rect(f.tex[3])
    local s = math.max(604 / 296, 600 / 332)
    local cut = (332 - 600 / s) / 2
    check(near(w1 + w2, 604, 1e-6) and near(h1 + h3, 600, 1e-6) and near(f.tex[1].__coord[3], cut / 256, 1e-6)
        and near(f.tex[2].__coord[2], 40 / 64, 1e-6) and near(f.tex[3].__coord[4], (332 - cut - 256) / 128, 1e-6)
        and near(w1 / (256 * f.tex[1].__coord[2]), s, 1e-6),
        "talents: covering an area fills it with the picture (no dark padding), cropped to keep its shape")
    wipeCache()
    GetFileIDFromPath = function() return nil end
    C_Texture = { GetAtlasInfo = function(name)
        if name == "talents-background-mage-fire" then return { file = 777, width = 1600, height = 800 } end
    end }
    art = Art.TreeArt("MAGE", 2)
    check(art and art.kind == "atlas", "talents: the modern art when the classic is missing")
    Art.Cover(f, art, 604, 600)
    check(f.tex[1].__texture == 777 and not f.tex[2]:IsShown(), "talents: modern art is one picture")
    wipeCache()
    C_Texture = nil
    check(Art.TreeArt("MAGE", 2) == nil, "talents: neither, nothing")
    wipeCache()
    GetFileIDFromPath = nil
end

-- Game art in page cards ------------------------------------------------------------------
do
    local Art = ns.Art
    for k in pairs(Art.treeCache) do Art.treeCache[k] = nil end
    local function shows(ctl, file)
        local t = ctl and ctl.card.tex and ctl.card.tex[1]
        return t and t:IsShown() and t.__texture == "Interface\\TalentFrame\\" .. file .. "-TopLeft"
            and near(t:GetAlpha(), Art.CARD_ALPHA) and ctl.card.bg:GetAlpha() == 1
    end
    ns.Crafting.selected, ns.Crafting.member = nil, nil
    ns.Crafting:Refresh()
    check(shows(ns.Settings.whoArt, "MageFire"), "art: Settings shows Mage: Fire, whatever our class")
    check(shows(ns.Roster.poolArt, "PriestHoly") and shows(ns.Attendance.tableArt, "PaladinHoly")
        and shows(ns.Loot.tableArt, "DruidRestoration") and shows(ns.Crafting.rightArt, "ShamanElementalCombat"),
        "art: each page has its own picture, faint, in a solid card")
    -- the picture reaches every edge of the card
    local who = ns.Settings.whoArt.card
    local cl, ct, cw, ch = STUB.rect(who)
    local l, r, t, b = math.huge, -math.huge, -math.huge, math.huge
    for _, tx in ipairs(who.tex) do
        if tx:IsShown() then
            local xl, xt, xw, xh = STUB.rect(tx)
            l, r, t, b = math.min(l, xl), math.max(r, xl + xw), math.max(t, xt), math.min(b, xt - xh)
        end
    end
    check(near(l, cl, 1e-6) and near(r, cl + cw, 1e-6) and near(t, ct, 1e-6) and near(b, ct - ch, 1e-6),
        "talents: the art fills the whole card, edge to edge")
    -- Crafting: each profession its own picture; gathering ones aren't listed
    local Cr = ns.Crafting
    ns.Sync:Apply(ns.Sync.collections.profs, { id = "Raider09-Realm", author = "Raider09-Realm", by = "Raider09-Realm",
        rev = ns.Now(), t = ns.Now(), list = "Blacksmithing:100:150|Mining:50:75|Engineering:5:75|Tailoring:10:75" }, true)
    Cr.selected, Cr.member = nil, nil
    ns.Editor:ShowTab("crafting")
    local listed = {}
    for _, r in ipairs(Cr.left.rows) do if r:IsShown() then listed[r.name:GetText()] = true end end
    check(listed.Blacksmithing and listed.Engineering and not listed.Mining and not listed.Fishing and not listed.Herbalism
        and not listed.Skinning and not listed["First Aid"], "crafting: gathering professions, First Aid and Fishing aren't listed")
    check(shows(Cr.rightArt, "ShamanElementalCombat"), "art: Crafting's own picture until a profession is picked")
    Cr.selected = "Blacksmithing"
    Cr:Refresh()
    check(shows(Cr.rightArt, "WarriorArms"), "art: Blacksmithing shows Arms Warrior")
    Cr.selected = "Tailoring"
    Cr:Refresh()
    check(shows(Cr.rightArt, "MageFrost"), "art: Tailoring shows Frost Mage")
    Cr.selected = "Engineering"
    Cr:Refresh()
    check(shows(Cr.rightArt, "MageArcane"), "art: Engineering shows Arcane Mage")
    Cr.ART.Engineering = nil
    Cr:Refresh()
    check(shows(Cr.rightArt, "ShamanElementalCombat"), "art: a profession without its own keeps the page's picture")
    Cr.ART.Engineering = "Mage: Arcane"
    Cr.selected = "Mining"
    Cr:Refresh()
    check(Cr.selected == nil, "crafting: a hidden profession can't stay picked")
    check(Cr.ART.Alchemy == "Shaman: Elemental" and Cr.ART.Cooking == "Druid: Restoration" and Cr.ART.Enchanting == "Priest: Discipline"
        and Cr.ART.Leatherworking == "Druid: Feral" and ns.Art.Find("Talent trees", Cr.ART.Leatherworking)
        and ns.Art.Find("Talent trees", Cr.ART.Enchanting), "art: every profession's picture is in the gallery")

    ns.Editor:ShowTab("games")
    check(shows(ns.Wowdle.sideArt, "MageArcane"), "art: Wowdle's guild card too")
    SlashCmdList.POGRAID("duels")
    check(shows(ns.Duels.boardArt, "RogueSubtlety"), "art: Subtlety Rogue behind the ranked duels leaderboard")

    -- try another picture on a page from the gallery
    SlashCmdList.POGRAID("art")
    local g = Art.frame
    STUB.Script(g.list.rows[1], "OnClick")
    local tile = g.grid.tiles[9]
    check(tile.label:GetText() == "Hunter: Survival", "art: (the ninth talent picture)")
    STUB.Script(tile, "OnClick")
    local big = g.big
    local labels, rosterBtn = {}, nil
    for i, btn in ipairs(big.uses) do
        labels[i] = btn.label:GetText()
        if btn.key == "roster" then rosterBtn = btn end
    end
    check(big:IsShown() and big.useLabel:GetText() == "Use on"
        and table.concat(labels, ",") == "Roster,Attendance,Loot,Crafting,Wowdle,Duels,Settings" and not rosterBtn.selected,
        "art: the big view offers Use on each page")
    local _, _, bw = STUB.rect(big)
    local ll = STUB.rect(big.uses[1])
    local lastL, _, lastW = STUB.rect(big.uses[#big.uses])
    local backL = STUB.rect(big.back)
    check(ll > STUB.rect(big.useLabel) and lastL + lastW <= backL - 4, "art: the Use on buttons fit beside Back")
    STUB.Script(rosterBtn, "OnClick")
    check(ns.db.art.roster[1] == "Talent trees" and ns.db.art.roster[2] == "Hunter: Survival"
        and shows(ns.Roster.poolArt, "HunterSurvival") and rosterBtn.selected, "art: Use on puts it on that page at once")
    STUB.Script(big.back, "OnClick")
    STUB.Script(g.grid.tiles[1], "OnClick")
    check(not rosterBtn.selected, "art: another picture isn't marked for that page")
    g:Hide()
    ns.db.art = nil
    ns.Roster.poolArt:Show(Art.PickFor("roster"))
    check(shows(ns.Roster.poolArt, "PriestHoly"), "art: without a pick, the page's own picture")

    -- a card drops the art when the client has none
    local f = CreateFrame("Frame", nil, UIParent)
    f:SetPoint("TOPLEFT", 0, 0)
    f:SetSize(200, 300)
    f.bg = f:CreateTexture()
    local ctl = Art.CardArt(f)
    ctl:Set("MAGE", 1)
    check(f.tex[1]:IsShown(), "talents: (a card with art)")
    GetFileIDFromPath = function() return nil end
    for k in pairs(Art.treeCache) do Art.treeCache[k] = nil end
    ctl:Set("MAGE", 1)
    check(not f.tex[1]:IsShown(), "talents: no art in this client, a plain card")
    GetFileIDFromPath = nil
    for k in pairs(Art.treeCache) do Art.treeCache[k] = nil end
end

-- Home: our spec's remastered talent art on the message board -----------------------------
do
    local Art, Home = ns.Art, ns.Home
    local spec, specName = nil, nil
    GetSpecialization = function() return spec end
    GetSpecializationInfo = function(i) return 250 + i, specName end
    local board = Home.boardCard
    local function art() return board.tex and board.tex[1] end
    -- no spec yet: our first tree (the classic picture, no remastered one here)
    ns.Editor:ShowTab("home")
    check(art() and art():IsShown() and art().__texture == "Interface\\TalentFrame\\HunterBeastMastery-TopLeft"
        and near(art():GetAlpha(), Art.CARD_ALPHA) and board.bg:GetAlpha() == 1,
        "home: the message board shows our class's art, faint, before we pick a spec")
    -- our spec's remastered picture
    spec, specName = 2, "Marksmanship"
    C_Texture = { GetAtlasInfo = function(name)
        if name:find("^talents%-background%-hunter%-") then return { file = name, width = 1600, height = 800 } end
    end }
    ns.Editor:ShowTab("settings")
    ns.Editor:ShowTab("home")
    check(art().__texture == "talents-background-hunter-marksmanship" and (board.tex[2] == nil or not board.tex[2]:IsShown()),
        "home: our current spec's remastered picture")
    -- the client's order may differ: matched by name
    spec, specName = 3, "Beast Mastery"
    STUB.Fire("PLAYER_SPECIALIZATION_CHANGED", "player")
    check(art().__texture == "talents-background-hunter-beastmastery", "home: switching spec changes it, matched by name")
    check(Art.MySpec() == 1, "home: (Beast Mastery is the first tree)")
    -- no remastered picture for it: the classic one
    C_Texture = nil
    spec, specName = 3, "Survival"
    Home:RefreshArt()
    check(art().__texture == "Interface\\TalentFrame\\HunterSurvival-TopLeft", "home: the classic picture when there's no remastered one")
    GetSpecialization, GetSpecializationInfo = nil, nil

    check(Home.header.tex == nil, "home: no art behind the banner")

    -- plain card titles (Jake: no icons on Home)
    check(Home.boardCard.icon == nil and Home.onlineCard.icon == nil and Home.lootCard.icon == nil and Home.groupCard.icon == nil
        and near(STUB.rect(Home.onlineCard.title), STUB.rect(Home.onlineCard) + 10), "home: plain card titles, no icons")
end

-- Friend feedback: off spec, kudos total, everyone you've grouped with, Group finder to LFG --
do
    local P, Sync = ns.Profiles, ns.Sync
    local me = Sync:Me()
    ns.Editor:ShowTab("profiles")
    P:Open(me)
    -- off spec: picked in Edit, shown in the banner, shared with the profile
    local saved = P:Mine().content
    local savedRole, savedOff = saved.role, saved.off
    local entries = P:EditMenu()
    local offHeader, offDps
    for _, e in ipairs(entries) do
        if e.text == "Off spec" then offHeader = true end
        if offHeader and e.text:find("DPS", 1, true) then offDps = offDps or e end
    end
    P:Save({ role = "H" })
    offDps.func()
    local info = P.banner.info:GetText()
    check(offHeader and P:Mine().content.off == "D" and info:find("Heals", 1, true) and info:find("off spec", 1, true)
        and info:find("DPS", 1, true), "profiles: an off spec, shown beside the main role")
    check(Sync:Store("profile")[me].off == "D", "profiles: the off spec is shared")
    local def = Sync.collections.profile
    local bad = {}
    for k, v in pairs(Sync:Store("profile")[me]) do bad[k] = v end
    bad.off, bad.rev = "DPS", bad.rev + 1
    check(not Sync:Apply(def, bad, true), "profiles: an odd off spec is refused")
    -- kudos: your own total, on your own profile only
    local _, _, total = P:Kudos(me)
    check(P.kudosCard.meta:GetText() == (total > 0 and (total .. " received") or ""), "profiles: your own kudos total, on your page")
    -- everyone you've grouped with
    P:Mine().together["Raider05-Realm"] = 3 * 3600 + 20 * 60
    P:Mine().together["Raider06-Realm"] = 30
    P:Refresh()
    check(P.topCard.all:IsShown(), "profiles: See all on your own Most played with")
    local menu
    local show = ns.UI.ShowMenu
    ns.UI.ShowMenu = function(_, e) menu = e end
    STUB.Script(P.topCard.all, "OnClick")
    ns.UI.ShowMenu = show
    local found
    for _, e in ipairs(menu or {}) do if e.text:find("3h 20m", 1, true) then found = e end end
    local brief = false
    for _, e in ipairs(P:Together()) do if e[1] == P:Main("Raider06-Realm") and e[2] < 60 then brief = true end end
    check(menu and menu[1].text == "Grouped with" and found and #menu == #P:Together() + 1 and not brief,
        "profiles: See all lists everyone you've grouped with and for how long (not a moment's group)")
    check(P.Duration(45 * 60) == "45m" and P.Duration(2 * 3600) == "2h" and P.Duration(3 * 3600 + 5 * 60) == "3h 5m",
        "profiles: times read 45m, 2h, 3h 5m")
    P:Open("Raider03-Realm")
    check(not P.topCard.all:IsShown() and P.kudosCard.meta:GetText() == "", "profiles: neither on someone else's page")
    P:Mine().together["Raider05-Realm"] = nil
    P:Mine().together["Raider06-Realm"] = nil
    P:Save({ role = savedRole or false, off = savedOff or false })

    -- Home's Group finder card opens the LFG tab
    ns.Editor:ShowTab("home")
    STUB.Script(ns.Home.groupCard, "OnMouseUp", "LeftButton")
    check(ns.Editor.currentTab == "lfg", "home: clicking the Group finder card opens LFG")
end

-- Classic look: the game's gold, borders, red buttons, check boxes, highlights, sounds -----
do
    local UI = ns.UI
    check(UI.DEFAULT_THEME == "night" and ns.db.settings.theme == "night" and UI.theme == "night" and UI.classic
        and UI.ACCENT[1] == 1 and UI.ACCENT[2] == 0.82, "classic: the Night theme by default (Jake's pick), gold instead of blue")
    -- body text: the theme's pale yellow, never pure white
    local stoneT = UI.Theme("night")
    local probe = UI.Text(CreateFrame("Frame"), 11)
    check(UI.TEXT[1] == stoneT.text[1] and UI.TEXT[3] == stoneT.text[3] and UI.TEXT[1] < 0.92
        and probe.__textColor[1] == UI.TEXT[1] and probe.__textColor[3] == UI.TEXT[3], "classic: body text is the theme's colour, not white")
    check(ns.Home.boardCard.thread.body.__textColor[3] == UI.TEXT[3], "classic: text that used to be set white follows the theme")
    -- the navigation band: the theme's solid colour, the marble over it, lit from above
    local bandTex = CreateFrame("Frame"):CreateTexture()
    UI.Band(bandTex, CreateFrame("Frame"):CreateTexture())
    check(UI.BAND[1] == stoneT.band[1] and UI.BAND[4] == 1 and bandTex.__color[1] == UI.BAND[1] and bandTex.marble
        and bandTex.marble.__texture == UI.SURFACE and bandTex.marble.__blend == "ADD" and bandTex.shade.__gradient
        and bandTex.shade.__gradient[3].a == 0.08, "classic: the navigation band is textured and lit, not flat")
    -- the main window: the game's metal frame (as on Professions), the strip above the window
    local f = ns.Editor.frame
    local m = ns.Editor.metal
    local fl, ft, fw, fh = STUB.rect(f)
    local el, et = STUB.rect(m.edge)
    local sl, st, sw, sh = STUB.rect(m.strip)
    local pl, pt = STUB.rect(m.portrait)
    check(m and m.edge.__layout == "PortraitFrameTemplate" and f.frameBorder == nil and el == fl and et == ft + 21
        and m.edge:GetFrameLevel() > f:GetFrameLevel() + 20 and f.stone and f.stone.__texture == UI.SURFACE
        and not f.edges[1]:IsShown(), "classic: the window wears the game's metal frame, its strip above the window, on the theme's surface")
    check(sl == fl and st == ft + 21 and sh == 21 and m.title:GetText() == "Pog Guild Tools" and m.title.__textColor[2] == 0.82
        and not ns.Editor.bandTitle:IsShown(), "classic: the title sits centred in the strip, not in the band")
    check(pl == fl - 5 and pt == ft + 28 and m.portrait:GetFrameLevel() < m.edge:GetFrameLevel()
        and m.portrait.icon.__texture == ns.MEDIA .. "logo", "classic: our logo in the corner's portrait ring")
    check(ns.Editor.closeBtn == m.close and m.close.inStrip and m.close:GetParent() == m.strip, "classic: the X in the strip")
    STUB.Script(m.close, "OnClick")
    check(not f:IsShown(), "classic: the strip's X closes the window")
    f:Show()
    -- the other windows wear it too, their names in the strip
    UI.CopyBox("Loot for Discord", "y")
    check(PogRaidCopy.metal and PogRaidCopy.metal.edge.__layout == "PortraitFrameTemplate"
        and PogRaidCopy.metal.title:GetText() == "Loot for Discord", "classic: the copy box wears the metal frame, its title in the strip")
    PogRaidCopy:Hide()
    ns.Art:Toggle()
    check(PogRaidArt.metal and PogRaidArt.metal.title:GetText() == "Art gallery" and PogRaidArt.close == PogRaidArt.metal.close,
        "classic: the art gallery wears the metal frame")
    PogRaidArt:Hide()
    ns.Viewer:Build()
    local vf = ns.Viewer.frame
    check(ns.Viewer.title:GetParent() ~= nil and vf.frameBorder == nil, "classic: the raid plan viewer wears the metal frame")
    -- small prompts keep the dialog border
    UI.Compose({ heading = "x" }, function() end)
    local cb = UI.composeFrame.frameBorder
    local cl, ct = STUB.rect(UI.composeFrame)
    local bl, bt = STUB.rect(cb)
    check(cb and cb.__backdrop.edgeFile == UI.FILES.dialog and bl == cl - 10 and bt == ct + 10, "classic: prompts wear the dialog border")
    UI.composeFrame:Hide()
    -- without the game's layouts: the dialog border
    local nsu = NineSliceUtil
    NineSliceUtil = nil
    local bare = CreateFrame("Frame")
    bare.edges = {}
    check(UI.PortraitFrame(bare, "x", "y") == nil, "classic: no layouts, no metal frame (the dialog border instead)")
    NineSliceUtil = nsu
    -- menus: the tooltip border
    UI.ShowMenu(ns.Editor.closeBtn, { { text = "x" } })
    check(UI.menuFrame.frameBorder and UI.menuFrame.frameBorder.__backdrop.edgeFile == UI.FILES.tooltip, "classic: menus wear the tooltip border")
    UI.HideMenu()
    -- the main action is the red panel button; it presses and greys out like the game's
    UI.Compose({ heading = "x", button = "Post" }, function() end)
    local sub = UI.composeFrame.submit
    check(sub.red and #sub.red == 3 and sub.red[2].__texture == UI.FILES.red .. "Up" and not sub.bg:IsShown()
        and sub.label.__textColor[1] == 1 and sub.label.__textColor[2] == 0.82, "classic: the main button is the game's red button")
    STUB.Script(sub, "OnMouseDown")
    local down = sub.red[1].__texture
    STUB.Script(sub, "OnMouseUp")
    check(down == UI.FILES.red .. "Down" and sub.red[1].__texture == UI.FILES.red .. "Up", "classic: it presses down")
    sub:SetEnabledState(false)
    check(sub.red[3].__texture == UI.FILES.red .. "Disabled" and sub.label.__textColor[1] == 0.5, "classic: and greys out")
    sub:SetEnabledState(true)
    UI.composeFrame:Hide()
    -- check boxes: the game's box and tick, with its sounds; and the switch itself
    ns.Editor:ShowTab("settings")
    local minimap = ns.Settings.checks[1]
    check(minimap.frameTex and minimap.frameTex.__texture == UI.FILES.check .. "Up" and minimap.mark.__texture == UI.FILES.check .. "Check"
        and not minimap.box.bg:IsShown(), "classic: check boxes are the game's")
    STUB.sounds = {}
    STUB.Script(minimap, "OnClick")
    STUB.Script(minimap, "OnClick")
    check(STUB.sounds[1] == SOUNDKIT.IG_MAINMENU_OPTION_CHECKBOX_OFF and STUB.sounds[2] == SOUNDKIT.IG_MAINMENU_OPTION_CHECKBOX_ON,
        "classic: ticking makes the game's click")
    -- the Theme picker: the current one on the button, a menu of all, picking one saves and reloads
    local tb = ns.Settings.themeBtn
    local showMenu, themeMenu = UI.ShowMenu, nil
    UI.ShowMenu = function(_, entries) themeMenu = entries end
    STUB.Script(tb, "OnClick")
    UI.ShowMenu = showMenu
    local names = {}
    for i = 2, #themeMenu do names[#names + 1] = themeMenu[i].text end
    check(tb.label:GetText() == "Night" and themeMenu[1].text == "Theme"
        and table.concat(names, ",") == "   Stone,   Ember,   Sandstone,   Leather,> Night,   Plain (modern)", "classic: Settings has a Theme picker")
    local rb = ns.Settings.reloadBtn
    check(rb and not rb:IsShown() and rb.__attr.type == "macro" and rb.__attr.macrotext == "/reload" and rb.__secure
        and rb:GetParent() == UIParent, "classic: the Reload button is the game's secure /reload, on UIParent, hidden until needed")
    STUB.printed = {}
    themeMenu[3].func()
    check(ns.db.settings.theme == "ember" and tb.label:GetText() == "Ember" and rb:IsShown() and printedContains("Click Reload"),
        "classic: picking a theme saves it and offers Reload (the addon can't reload itself)")
    check(rb.__anchor and rb.__anchor.rel == ns.Settings.general, "classic: Reload sits on the Settings card while offered")
    -- combat: a secure button inside the window used to lock all of it (closing, Esc, tabs, dragging)
    STUB.blocked = nil
    STUB.Fire("PLAYER_REGEN_DISABLED")
    check(not rb:IsShown() and rb.__anchor == nil, "reload: combat starting lets go of the button")
    STUB.combat = true
    local okClose = pcall(ns.Editor.Toggle, ns.Editor, "settings")
    local okOpen = pcall(ns.Editor.Toggle, ns.Editor, "settings")
    local okTab = pcall(ns.Editor.ShowTab, ns.Editor, "home")
    local okBack = pcall(ns.Editor.ShowTab, ns.Editor, "settings")
    check(okClose and okOpen and okTab and okBack and not STUB.blocked,
        "reload: in combat the window still closes, opens and changes tabs after Reload was offered")
    STUB.combat = false
    STUB.Fire("PLAYER_REGEN_ENABLED")
    check(rb:IsShown() and rb.__anchor and rb.__anchor.rel == ns.Settings.general, "reload: offered again once combat ends")
    ns.Editor:ShowTab("home")
    check(not rb:IsShown(), "reload: leaving Settings hides it")
    ns.Editor:ShowTab("settings")
    check(rb:IsShown(), "reload: coming back to Settings shows it while still wanted")
    ns.db.settings.theme = "night"
    ns.Settings:ThemePicked()
    check(not rb:IsShown() and tb.label:GetText() == "Night", "classic: back to the theme in use, no reload needed")
    -- each theme sets its colours (and Plain is the modern look); Stone put back after
    UI.SetTheme("leather")
    local timber = UI.Theme("leather")
    check(UI.classic and UI.CARD[1] == timber.card[1] and UI.BACKING[1] == timber.backing[1] and UI.TEXT[2] == timber.text[2]
        and UI.CARD_EDGE == timber.edge and UI.BACKING[1] > UI.CARD[1] and UI.SURFACE == timber.surface
        and UI.Surface() == timber.surface and UI.SURFACE_TINT == 0.55, "classic: Leather sets its leather, turned down, and warm browns")
    local tcard = CreateFrame("Frame")
    UI.Card(tcard)
    local tbandTex = CreateFrame("Frame"):CreateTexture()
    UI.Band(tbandTex, CreateFrame("Frame"):CreateTexture())
    check(tcard.marble.__texture == timber.surface and tbandTex.marble.__texture == timber.surface
        and tcard.marble.__vertex[1] == 0.55 and tbandTex.marble.__vertex[1] == 0.55,
        "classic: cards and the band wear the theme's surface at its strength")
    local surfaces = {}
    for _, t in ipairs(UI.THEMES) do if t.surface then surfaces[t.surface] = true end end
    local distinct = 0
    for _ in pairs(surfaces) do distinct = distinct + 1 end
    check(distinct == 4 and UI.Theme("ember").surface == UI.Theme("stone").surface, "classic: four surfaces (Stone and Ember share marble)")
    local hasFile = GetFileIDFromPath
    GetFileIDFromPath = function(p) if p:find("Marble") then return 374154 end end
    check(UI.Surface() == UI.FILES.marble, "classic: a surface this client lacks falls back to marble")
    GetFileIDFromPath = hasFile
    UI.SetTheme("plain")
    check(not UI.classic and UI.theme == "plain", "classic: Plain is the modern look")
    UI.SetTheme("night")
    -- tabs and the window make the character window's sounds
    STUB.sounds = {}
    STUB.Script(ns.Editor.tabButtons.home, "OnClick")
    check(STUB.sounds[1] == SOUNDKIT.IG_CHARACTER_INFO_TAB and ns.Editor.currentTab == "home", "classic: tabs make the tab sound")
    STUB.sounds = {}
    f:Hide()
    f:Show()
    check(STUB.sounds[1] == SOUNDKIT.IG_CHARACTER_INFO_CLOSE and STUB.sounds[2] == SOUNDKIT.IG_CHARACTER_INFO_OPEN,
        "classic: the window opens and closes with the game's sounds")
    -- lists: the quest log's bar for the selected row, a gold glow on hover, gold dividers
    ns.Editor:ShowTab("wishlist")
    local row = ns.Wishlist.side.rows[1]
    local gr = row.sel.__gradient
    check(gr and gr[1] == "HORIZONTAL" and gr[2].a == UI.SEL_WASH[1] and gr[3].a == UI.SEL_WASH[2] and gr[2].g == 0.80,
        "classic: the selected row is a gold wash, fading left to right (0.16)")
    local t = f:CreateTexture()
    UI.Hover(t, 0.05)
    local line = f:CreateTexture()
    UI.Line(line, 0.06)
    check(t.__color[1] == 1 and t.__color[2] == 0.82 and t.__blend == "ADD" and line.__color[3] < line.__color[1],
        "classic: hovers glow gold, dividers are gold")
    -- parchment where you read
    ns.Editor:ShowTab("profiles")
    local P = ns.Profiles
    check(P.aboutCard.parchment and P.kudosCard.parchment and P.aboutCard.parchment.__texture == UI.FILES.parchment
        and P.aboutCard.parchment.__alpha == 0.2, "classic: About me and Kudos sit on faint parchment")
    -- the plain look keeps the old helpers
    UI.classic = false
    local p1, p2, p3 = f:CreateTexture(), f:CreateTexture(), CreateFrame("Frame")
    UI.Hover(p1, 0.05)
    UI.SelBar(p2, 0.12)
    p3.edges = {}
    UI.Window(p3)
    check(p1.__color[2] == 1 and p1.__blend == nil and p2.__color and p2.__texture == nil and p3.frameBorder == nil
        and UI.Parchment(CreateFrame("Frame")) == nil, "classic: off, the plain tints and no borders")
    STUB.sounds = {}
    UI.Sound("IG_CHARACTER_INFO_TAB")
    check(#STUB.sounds == 0, "classic: off, no interface sounds")
    UI.classic = true
end

-- Probe and slash commands run clean ------------------------------------------------------
do
    STUB.printed = {}
    SlashCmdList.POGRAID("probe")
    check(printedContains("probe: client 1.60.1") and printedContains("map art: 1 layer(s), 1002x668"), "probe: reports client and map art")
    STUB.Deliver("Jake-Realm")
    check(printedContains("self whisper test"), "probe: self whisper round trip")
    STUB.Fire("ENCOUNTER_START", 3001, "Stormcaller Vael", 14, 20)
    check(ns.db.encounters["3001"] == "Stormcaller Vael", "encounters: engaged bosses are remembered")
    SlashCmdList.POGRAID("reset")
    SlashCmdList.POGRAID("nonsense")
    check(printedContains("/pog opens"), "slash: help for unknown command")
end

-- Alts in other guilds (0.16.1) ---------------------------------------------------------
do
    local G0, keyA = ns.db.guild, ns.GuildKey()
    local savedGuild, savedName, savedPlayer = STUB.guild, STUB.guildName, STUB.player
    local function inGuild(g)
        local n = 0
        for _, p in pairs(g.players) do if p.inGuild then n = n + 1 end end
        return n
    end
    local membersA, inA, feedA = ns.Count(G0.players), inGuild(G0), #G0.feed
    check(keyA == "Pog Squad" and ns.db.guilds[keyA] == G0, "guilds: our guild's data lives under its name")

    -- an alt in another guild
    STUB.player, STUB.guildName = "Bankalt", "Other Guild"
    STUB.guild = { { name = "Bankalt-Realm", rankIndex = 0, level = 10, online = true, class = "MAGE" },
        { name = "Stranger-Realm", rankIndex = 1, level = 60, online = false, class = "PRIEST" } }
    STUB.Fire("PLAYER_GUILD_UPDATE")
    local GB = ns.db.guild
    check(GB ~= G0 and ns.GuildKey() == "Other Guild" and ns.db.guilds[keyA] == G0, "guilds: another guild gets its own data")
    ns.Roster:ScanGuild()
    ns.Roster:ScanGuild()
    check(inGuild(G0) == inA and #G0.feed == feedA and ns.Count(GB.players) == 2 and inGuild(GB) == 2 and #GB.feed == 0,
        "guilds: the alt's guild leaves ours alone: nobody 'left', no 'joined' flood")
    check(ns.Sync:Store("posts") ~= ns.db.sync[keyA].posts and ns.Attendance:Key("Stranger") == "Stranger-Realm"
        and ns.Attendance:Key("Raider01") ~= "Raider01-Realm", "guilds: shared data and name lookups are per guild too")

    -- back on the main; the roster can arrive before the client says the guild changed
    STUB.player, STUB.guild, STUB.guildName = savedPlayer, savedGuild, savedName
    STUB.Fire("GUILD_ROSTER_UPDATE")
    check(ns.db.guild == G0 and #G0.feed == feedA and ns.Count(G0.players) == membersA and inGuild(G0) == inA
        and ns.Attendance:Key("Raider01") == "Raider01-Realm", "guilds: back on the main, everything as it was")

    -- logging out: the pointer isn't saved (it would be a second copy); loading picks it again
    STUB.Fire("PLAYER_LOGOUT")
    check(PogRaidDB.guild == nil and PogRaidDB.guilds[keyA] == G0, "guilds: saved once, under its guild")
    STUB.Fire("ADDON_LOADED", "PogRaid")
    check(ns.db.guild == G0, "guilds: loading picks this guild's data again")

    -- a save from 0.16.0 or older: one table for every guild, given to the guild it belongs to,
    -- even when an alt in another guild logs in first
    local old = { players = { ["Jake-Realm"] = { inGuild = true, rankIndex = 0 } }, feed = { { kind = "old" } } }
    PogRaidDB.version, PogRaidDB.guild, PogRaidDB.guilds, PogRaidDB.charGuild = 2, old, {}, {}
    STUB.player, STUB.guildName = "Bankalt", "Other Guild"
    STUB.guild = { { name = "Bankalt-Realm", rankIndex = 0, level = 10, online = true, class = "MAGE" } }
    STUB.Fire("ADDON_LOADED", "PogRaid")
    check(ns.db.guild ~= old and ns.db.legacyGuild == old and #ns.db.guild.feed == 0, "guilds: an old save waits while an alt in another guild plays")
    STUB.Fire("PLAYER_LOGOUT")
    STUB.player, STUB.guild, STUB.guildName = savedPlayer, savedGuild, savedName
    STUB.Fire("ADDON_LOADED", "PogRaid")
    check(ns.db.guild == old and ns.db.guilds[keyA] == old and ns.db.legacyGuild == nil and old.feed[1].kind == "old",
        "guilds: and goes to its own guild when one of its members logs in")

    -- put the test's guild back
    STUB.Fire("PLAYER_LOGOUT")
    PogRaidDB.guilds[keyA] = G0
    STUB.Fire("ADDON_LOADED", "PogRaid")
    check(ns.db.guild == G0, "guilds: (test guild restored)")

    -- 0.16.3: on connected realms the game names the guild's realm only some of the time; 0.16.2
    -- keyed guilds by realm too and split one guild into two tables that took turns
    local posts = ns.Sync:Store("posts")
    for _, realm in ipairs({ "OtherRealm", false, "OtherRealm" }) do
        STUB.guildRealm = realm or nil
        STUB.Fire("PLAYER_GUILD_UPDATE")
        STUB.Fire("GUILD_ROSTER_UPDATE")
    end
    STUB.guildRealm = nil
    check(ns.db.guild == G0 and ns.GuildKey() == "Pog Squad" and ns.Sync:Store("posts") == posts and ns.Count(ns.db.guilds) == 2,
        "guilds: one guild stays one table, whatever realm the game names for it")

    -- just after login the game can say "not in a guild": no roster is filed under "no guild"
    STUB.Fire("PLAYER_LOGOUT")
    PogRaidDB.charGuild = {}
    ns.guildKnown = nil
    STUB.guildLoading = true
    STUB.Fire("ADDON_LOADED", "PogRaid")
    STUB.Fire("PLAYER_LOGIN")
    check(ns.GuildKey() == nil and ns.guildKey == nil and ns.db.guild ~= G0, "guilds: 'not in a guild' just after login isn't believed yet")
    local none = PogRaidDB.guilds[ns.NO_GUILD]
    local noneBefore = none and ns.Count(none.players) or 0
    STUB.guildLoading, STUB.guildNameLoading = nil, true
    STUB.Fire("GUILD_ROSTER_UPDATE")
    check((PogRaidDB.guilds[ns.NO_GUILD] and ns.Count(PogRaidDB.guilds[ns.NO_GUILD].players) or 0) == noneBefore and ns.db.guild ~= G0
        and ns.Count(ns.db.guild.players) == 0 and #ns.db.guild.feed == 0,
        "guilds: a roster before the game names the guild isn't filed anywhere")
    STUB.guildNameLoading = nil
    STUB.Fire("GUILD_ROSTER_UPDATE")
    check(ns.db.guild == G0, "guilds: once it does, it's our guild's table")
    STUB.Advance(ns.GUILD_LOAD_WAIT + 1)
    check(ns.db.guild == G0, "guilds: (and stays it once the guild is known)")

    -- someone really not in a guild: "no guild" once the guild had time to load
    local savedG = STUB.guild
    STUB.guild = nil
    STUB.Fire("PLAYER_GUILD_UPDATE")
    check(ns.GuildKey() == ns.NO_GUILD and ns.guildKey == ns.NO_GUILD, "guilds: out of a guild once the game is sure")
    STUB.guild = savedG
    STUB.Fire("PLAYER_GUILD_UPDATE")
    check(ns.db.guild == G0, "guilds: (back in it)")

    -- version 4 merges a guild split by 0.16.1 / 0.16.2 back into one, and empties "no guild"
    STUB.Fire("PLAYER_LOGOUT")
    local splitA = { players = { ["Jake-Realm"] = { inGuild = true, rankIndex = 0 }, ["Raider01-Realm"] = { inGuild = true } },
        sessions = { n1 = { id = "n1", rev = 10, name = "Night A" } }, loot = {}, rosters = { r1 = { id = "r1", rev = 5, name = "Old" } },
        feed = { { t = 200, kind = "level", name = "Raider01-Realm", value = 60 } }, chat = {}, seenLoot = {}, fullScan = true }
    local splitB = { players = { ["Jake-Realm"] = { inGuild = true, rankIndex = 0 }, ["Raider02-Realm"] = { inGuild = true } },
        sessions = { n2 = { id = "n2", rev = 20, name = "Night B" } }, loot = { l1 = { id = "l1", rev = 3 } },
        rosters = { r1 = { id = "r1", rev = 9, name = "Newer" } },
        feed = { { t = 300, kind = "join", name = "Raider02-Realm" } }, chat = {}, seenLoot = {} }
    local bogus = { players = { ["Raider03-Realm"] = { inGuild = true }, ["Pugsley"] = { manual = true } },
        sessions = { n3 = { id = "n3", rev = 1, name = "Pug night" } }, loot = {}, rosters = {},
        feed = { { t = 100, kind = "join", name = "Raider03-Realm" } }, chat = { { t = 100, name = "x", text = "y" } }, seenLoot = {}, fullScan = true }
    local realGuilds, realSync = PogRaidDB.guilds, PogRaidDB.sync
    PogRaidDB.version = 3
    PogRaidDB.guilds = { ["Pog Squad-Realm9"] = splitA, ["Pog Squad-Realm10"] = splitB, [ns.NO_GUILD] = bogus }
    PogRaidDB.sync = {
        ["Pog Squad-Realm9"] = { posts = { p1 = { id = "p1", rev = 50, title = "newer" } }, profile = { u1 = { id = "u1", rev = 1 } } },
        ["Pog Squad-Realm10"] = { posts = { p1 = { id = "p1", rev = 40, title = "older" }, p2 = { id = "p2", rev = 7 } } } }
    PogRaidDB.charGuild = { ["Jake-Realm"] = "Pog Squad-Realm10" }
    STUB.Fire("ADDON_LOADED", "PogRaid")
    local merged = PogRaidDB.guilds["Pog Squad"]
    check(PogRaidDB.version == 5 and merged and PogRaidDB.guilds["Pog Squad-Realm9"] == nil and PogRaidDB.guilds["Pog Squad-Realm10"] == nil
        and ns.db.guild == merged, "merge: one table for the guild, in use")
    check(merged.players["Raider01-Realm"] and merged.players["Raider02-Realm"] and merged.sessions.n1 and merged.sessions.n2
        and merged.loot.l1 and merged.rosters.r1.name == "Newer" and merged.fullScan,
        "merge: everyone, every night and loot entry from both halves; the newer copy of a roster")
    check(#merged.feed == 2 and merged.feed[1].t == 300, "merge: both halves' activity, newest first")
    local store = PogRaidDB.sync["Pog Squad"]
    check(store and PogRaidDB.sync["Pog Squad-Realm9"] == nil and store.posts.p1.title == "newer" and store.posts.p2 and store.profile.u1,
        "merge: one shared store, the newer copy of each record")
    check(PogRaidDB.charGuild["Jake-Realm"] == "Pog Squad", "merge: characters remember the guild by name")
    -- the store names a real save had (found in Jake's data: one of them was skipped once)
    PogRaidDB.version = 3
    PogRaidDB.sync = {
        ["pog-CAMWOWUS1Realm9RPPvP"] = { profs = { a = { id = "a", rev = 9 } }, drops = { d = { id = "d", rev = 1 } } },
        ["pog-CAMWOWUS2Realm10RPPvP"] = { profs = { a = { id = "a", rev = 5 }, b = { id = "b", rev = 2 } } } }
    STUB.Fire("ADDON_LOADED", "PogRaid")
    local leftover = {}
    for k in pairs(PogRaidDB.sync) do if k ~= "pog" and k ~= "Pog Squad" then leftover[#leftover + 1] = k end end
    local pogStore = PogRaidDB.sync.pog
    check(#leftover == 0 and pogStore and pogStore.profs.a.rev == 9 and pogStore.profs.b and pogStore.drops.d,
        "merge: every split store is merged, none left behind (" .. table.concat(leftover, ", ") .. ")")
    local nb = PogRaidDB.guilds[ns.NO_GUILD]
    check(nb.players["Raider03-Realm"] == nil and nb.players["Pugsley"] and nb.sessions.n3 and #nb.feed == 0 and #nb.chat == 0
        and not nb.fullScan, "merge: 'no guild' loses the guild roster filed there, keeps its own nights and pugs")
    -- and the test's own data back
    STUB.Fire("PLAYER_LOGOUT")
    PogRaidDB.guilds, PogRaidDB.sync, PogRaidDB.charGuild = realGuilds, realSync, {}
    STUB.Fire("ADDON_LOADED", "PogRaid")
    check(ns.db.guild == G0, "merge: (test guild restored)")
end

-- Group listings: a malformed "2/5" is refused, and an old one can't break Home (0.16.2) -
do
    local Sync, Home = ns.Sync, ns.Home
    local def = Sync.collections.lfg
    local now = ns.Now()
    local function listing(over)
        local r = { id = "odd-1", rev = now, t = now, by = "Raider05-Realm", author = "Raider05-Realm", what = "Deadmines",
            exp = now + 1800, size = 2, max = 5 }
        for k, v in pairs(over or {}) do r[k] = v end
        return r
    end
    check(not Sync:Apply(def, listing({ max = false })) and not Sync:Apply(def, listing({ size = 0 }))
        and not Sync:Apply(def, listing({ size = 2.5 })) and not Sync:Apply(def, listing({ max = 99 })),
        "lfg: a listing with a size and no max, or odd numbers, is refused")
    local bad = listing()
    bad.max = nil
    check(not Sync:Apply(def, bad), "lfg: (a size with no max)")
    -- one saved by an older version before this check
    Sync:Store("lfg")["odd-1"] = bad
    ns.Editor:ShowTab("home")
    local ok = pcall(Home.Refresh, Home)
    local row
    for _, r in ipairs(Home.groupCard.rows or {}) do if r.item == bad or (r.item and r.item.id == "odd-1") then row = r end end
    check(ok and (row == nil or row.right:GetText() == "2/5"), "lfg: Home still draws, showing it as 2/5")
    Sync:Store("lfg")["odd-1"] = nil
    Home:Refresh()
end

-- Duels: a stray third report on a match can't split the guild's standings (0.16.2) -------
do
    local D, Sync = ns.Duels, ns.Sync
    local def = Sync.collections.duels
    local now = ns.Now()
    local function report(author, a, b, winner)
        return { id = "m-stray:" .. author, rev = now, t = now, by = author, author = author, match = "m-stray",
            a = a, b = b, winner = winner }
    end
    check(Sync:Apply(def, report("Raider01-Realm", "Raider01-Realm", "Raider02-Realm", "Raider01-Realm"))
        and Sync:Apply(def, report("Raider02-Realm", "Raider01-Realm", "Raider02-Realm", "Raider01-Realm")),
        "duels: (both players report the same result)")
    -- a third report on the same match, claiming a different pairing
    check(Sync:Apply(def, report("Raider03-Realm", "Raider03-Realm", "Raider01-Realm", "Raider03-Realm")),
        "duels: (a stray third report arrives)")
    -- every client walks the reports in its own order: try both ways round
    local realPairs = pairs
    local function ordered(desc)
        return function(t)
            local keys = {}
            for k in realPairs(t) do keys[#keys + 1] = k end
            table.sort(keys, function(x, y)
                x, y = tostring(x), tostring(y)
                if desc then return x > y end
                return x < y
            end)
            local i = 0
            return function()
                i = i + 1
                local k = keys[i]
                if k ~= nil then return k, t[k] end
            end, t, nil
        end
    end
    local outcomes = {}
    for _, desc in ipairs({ false, true }) do
        pairs = ordered(desc)
        local ok, list = pcall(D.Confirmed, D)
        pairs = realPairs
        local hit
        for _, c in ipairs(ok and list or {}) do if c.id == "m-stray" then hit = c end end
        outcomes[#outcomes + 1] = hit and (hit.a .. ">" .. hit.winner) or "none"
    end
    check(outcomes[1] == "Raider01-Realm>Raider01-Realm" and outcomes[2] == outcomes[1],
        "duels: the agreed match counts for everyone, whatever order a stray third report comes in ("
        .. table.concat(outcomes, " / ") .. ")")
    for _, who in ipairs({ "Raider01-Realm", "Raider02-Realm", "Raider03-Realm" }) do Sync:Store("duels")["m-stray:" .. who] = nil end
    D.cache = nil
end

-- 0.16.5 ------------------------------------------------------------------------------------
do
    local Home, Sync, Att, Roster, W, Games = ns.Home, ns.Sync, ns.Attendance, ns.Roster, ns.Wowdle, ns.Games
    local G = ns.db.guild
    local me = Sync:Me()
    local function mine(itemID)
        local n, rec = 0, nil
        for _, r in pairs(Sync:Store("drops")) do
            if r.author == me and not r.deleted and ns.Loot.ItemID(r.item) == itemID then n, rec = n + 1, r end
        end
        return n, rec
    end

    -- drops: the same item again is still one shared record (a dungeon farmed all night)
    local farm = STUB.Link(31001, "Farmed Blue", "0070dd")
    STUB.Fire("CHAT_MSG_LOOT", "You receive loot: " .. farm .. ".")
    local n1, r1 = mine(31001)
    local t1 = r1 and r1.t
    STUB.Advance(600)
    STUB.Fire("CHAT_MSG_LOOT", "You receive loot: " .. farm .. ".")
    local n2, r2 = mine(31001)
    check(n1 == 1 and n2 == 1 and r2.t == t1 and r2.id == me .. ":31001", "drops: the same item again is one record, not renewed within the hour")
    STUB.Advance(Home.DROP_RENEW)
    STUB.Fire("CHAT_MSG_LOOT", "You receive loot: " .. farm .. ".")
    local n3, r3 = mine(31001)
    check(n3 == 1 and r3.t > t1, "drops: an hour on, the record is renewed")
    local rows = 0
    for _, e in ipairs(Home:RecentLoot()) do if e.player == me and e.itemID == 31001 then rows = rows + 1 end end
    check(rows == 1, "drops: Recent loot shows a player's item once, however often they got it")
    -- an older version still shares one record per drop: shown once each, and a few per player
    local now = ns.Now()
    local before09 = 0
    for _, e in ipairs(Home:RecentLoot()) do if e.player == "Raider09-Realm" then before09 = before09 + 1 end end
    for i = 1, 6 do
        Sync:Apply(Sync.collections.drops, { id = "old-" .. i, rev = now, by = "Raider09-Realm", author = "Raider09-Realm", t = now - i,
            item = STUB.Link(32000 + (i % 2 == 0 and 99 or i), "Run " .. i, "0070dd"), q = 3 })
    end
    for i = 1, 12 do
        Sync:Apply(Sync.collections.drops, { id = "many-" .. i, rev = now, by = "Raider08-Realm", author = "Raider08-Realm", t = now - i,
            item = STUB.Link(33000 + i, "Other " .. i, "0070dd"), q = 3 })
    end
    local per = {}
    for _, e in ipairs(Home:RecentLoot()) do per[e.player] = (per[e.player] or 0) + 1 end
    check(per["Raider09-Realm"] == before09 + 4 and per["Raider08-Realm"] == Home.LOOT_PER_PLAYER,
        "drops: repeats collapse (4 different items in 6 drops), and one player fills at most 8 lines")
    for id, r in pairs(Sync:Store("drops")) do if id:find("^old%-") or id:find("^many%-") then Sync:Store("drops")[id] = nil end end
    Sync.index = nil

    -- late: there by the end of the first boss attempt is on time, however long the raid took to form
    local start = ns.Now() - 3 * 3600
    local night = { id = "pull-night", rev = ns.Now(), by = "Raider01-Realm", author = "Raider01-Realm", t = start, name = "Forming",
        start = start, stop = start + 7200, snaps = 24,
        seen = "Raider11-Realm:24:0:7200/Raider12-Realm:24:0:7200/Raider13-Realm:16:2400:7200/Raider14-Realm:12:3600:7200",
        bench = "", over = "", bosses = "Slow Trash Boss:1:3000" }
    check(Sync:Apply(Sync.collections.nights, night), "pull: (a shared night arrives)")
    local pn = G.sessions["pull-night"]
    check(Att:Status(pn, "Raider13-Realm") == "present" and Att:Credit(pn, "Raider13-Realm") == 1,
        "pull: 40 minutes after the raid gathered but before the first boss ended is on time")
    check(Att:Status(pn, "Raider14-Realm") == "late" and Att:Credit(pn, "Raider14-Realm") == 0.5, "pull: after the first boss is late")
    pn.bosses = {}
    check(Att:Status(pn, "Raider13-Realm") == "late", "pull: (with no boss yet, 15 minutes after the raid gathered)")
    Att:DeleteSession(pn)

    -- surnames: a first name from the game (your target, a raid frame) reaches the roster's full name
    G.players["Zed Alpha"] = { inGuild = true, class = "MAGE", level = 60, rankIndex = 3 }
    Att.keyCache = nil
    Roster.online["Zed Alpha"] = true
    STUB.sent = {}
    ns.Duels.outgoing, ns.Duels.agreed = nil, nil
    check(ns.Duels:Challenge("Zed") ~= false and STUB.sent[#STUB.sent].target == "Zed Alpha" and STUB.sent[#STUB.sent].text:find("^D1"),
        "surnames: challenging your target whispers their full name")
    ns.Duels.outgoing = nil
    local r = Roster:Current()
    local savedGroups, savedBench = r.groups, r.bench
    r.groups = { { "Zed Alpha" }, {}, {}, {}, {}, {}, {}, {} }
    local savedRoster, savedParty, wasLeader = STUB.roster, STUB.party, STUB.isLeader
    STUB.party, STUB.isLeader = nil, true
    STUB.roster = { { name = "Jake", rank = 2, class = "HUNTER", sub = 1 }, { name = "Zed", class = "MAGE", sub = 2 } }
    STUB.printed, STUB.invites = {}, {}
    Roster:Invite()
    check(#STUB.invites == 0 and printedContains("already in your group"), "surnames: someone in the raid under their first name isn't invited again")
    r.groups, r.bench = savedGroups, savedBench
    STUB.roster, STUB.party, STUB.isLeader = savedRoster, savedParty, wasLeader
    G.players["Zed Alpha"], Roster.online["Zed Alpha"] = nil, nil
    Att.keyCache = nil
    local canvas = ns.Viewer.canvas or (ns.Editor and ns.Editor.canvas)
    check(ns.SameName("Flyne", "Flyne Lee") and not ns.SameName("Flyne", "Flynn Lee"), "surnames: (a raid plan's dot is ours by first name too)")

    -- a new player is found by name straight away (the quick path never answers from an old list)
    Roster:Player("Brandnew Member").inGuild = true
    check(Att:Key("Brandnew") == "Brandnew Member" and Att:Key("Brandnew Member") == "Brandnew Member", "names: someone added a moment ago is found")
    G.players["Brandnew Member"] = nil
    Att.keyCache = nil

    -- pugs: met in a raid, remembered for the night, not put in the roster pool
    local savedInst, savedLead = STUB.instance, STUB.isLeader
    STUB.roster = { { name = "Jake", rank = 2, class = "HUNTER" }, { name = "Pugwash", class = "ROGUE" } }
    STUB.instance, STUB.isLeader = { "Skyreach Spire", "raid" }, true
    Att:Check()
    local sp = Att:Active()
    local pool = {}
    for _, n in ipairs(Roster:PoolNames()) do pool[n] = true end
    check(sp and sp.present["Pugwash"] == 1 and G.players["Pugwash"] and G.players["Pugwash"].pug and not G.players["Pugwash"].manual
        and not pool["Pugwash"], "pugs: on the night, with their class, but not in the roster pool")
    Att:End()
    Att:DeleteSession(sp)
    STUB.roster, STUB.instance, STUB.isLeader = savedRoster, savedInst, savedLead
    -- saves from before: the snapshot's pugs leave the pool, players added by hand stay
    G.players["Oldpug"] = { manual = true, class = "ROGUE" }
    Roster:AddManual("Handadded", "PRIEST")
    STUB.Fire("PLAYER_LOGOUT")
    PogRaidDB.version = 4
    STUB.Fire("ADDON_LOADED", "PogRaid")
    G = ns.db.guild
    check(PogRaidDB.version == 5 and G.players["Oldpug"].pug and not G.players["Oldpug"].manual and G.players["Handadded"].manual,
        "pugs: an old save's snapshot pugs leave the pool, players added by hand stay")
    G.players["Oldpug"], G.players["Handadded"], G.players["Pugwash"] = nil, nil, nil
    Att.keyCache = nil

    -- Wowdle: opening Games doesn't take the keyboard; clicking the board or /pog wowdle does
    local cur = W:Current()
    local savedGuesses = cur.guesses
    cur.guesses = {}
    ns.Editor:ShowTab("home")
    ns.Editor:ShowTab("games")
    Games:SetMode("wowdle")
    check(W:State() == "playing" and not W.input.__focus and W.status:GetText():find("click the board to type", 1, true),
        "wowdle: opening the page leaves the keyboard alone, and says how to type")
    STUB.Script(W.grid, "OnClick")
    check(W.input.__focus and not W.status:GetText():find("click the board", 1, true), "wowdle: clicking the board starts typing")
    W.input:ClearFocus()
    ns.Editor:ShowTab("home")
    SlashCmdList.POGRAID("wowdle")
    check(W.input.__focus, "wowdle: /pog wowdle is ready to type")
    W.input:ClearFocus()
    cur.guesses = savedGuesses
    W:Refresh()
    ns.Editor:ShowTab("home")

    -- a dev build (run from the project folder) doesn't tell the guild a newer version is out
    check(ns.DEV == nil and ns.WireVersion() == ns.VERSION, "dev: (the tests run a release build)")
    ns.DEV = true
    STUB.sent = {}
    ns.Version:Announce()
    check(ns.WireVersion() == ns.VERSION .. "-dev" and STUB.sent[#STUB.sent].text == "V" .. ns.VERSION .. "-dev", "dev: a dev build announces <version>-dev")
    ns.DEV = nil
    ns.Version.warned = nil
    STUB.printed = {}
    STUB.Fire("CHAT_MSG_ADDON", "PogRaid", "V99.0.0-dev", "GUILD", "Raider02-Realm")
    ns.Sync:OnPayload("F" .. ("A"):rep(ns.Sync.BUCKETS * 5) .. "0:99.0.0-dev", "Raider02-Realm")
    check(not printedContains("newer Pog Guild Tools") and not ns.Version.warned and ns.Version.seen["Raider02-Realm"] ~= "99.0.0-dev",
        "dev: which nobody takes for a newer version")
    STUB.Fire("CHAT_MSG_ADDON", "PogRaid", "V99.0.0", "GUILD", "Raider02-Realm")
    check(printedContains("newer Pog Guild Tools"), "dev: (a released one still is)")
    ns.Version.seen["Raider02-Realm"], ns.db.versions["Raider02-Realm"] = nil, nil

    -- sync: an expired record leaves every addon's fingerprint at the turn of the minute
    local lfd = Sync.collections.lfd
    local t0 = ns.Now()
    Sync:Apply(lfd, { id = "Raider06-Realm", author = "Raider06-Realm", by = "Raider06-Realm", rev = t0, t = t0, exp = t0 + 30,
        list = "The Deadmines", role = "T" })
    local idx1 = Sync:Index()
    local has1 = idx1.tags[Sync.Tag("fRaider06-Realm", t0)] ~= nil
    check(has1 and Sync:Index() == idx1, "sync: (a listing is in the fingerprint, which is kept for the minute)")
    STUB.Advance(120)
    local idx2 = Sync:Index()
    check(idx2 ~= idx1 and idx2.tags[Sync.Tag("fRaider06-Realm", t0)] == nil and Sync:Store("lfd")["Raider06-Realm"] ~= nil,
        "sync: expired, it leaves the fingerprint at the turn of the minute, before the next prune")
    Sync:Store("lfd")["Raider06-Realm"] = nil
    Sync.index = nil

    -- the loot log keeps a year
    local L = ns.Loot
    G.loot["ancient"] = { id = "ancient", t = ns.Now() - 400 * 86400, player = "Jake-Realm", itemID = 1, link = STUB.Link(1, "Old") }
    G.loot["recent"] = { id = "recent", t = ns.Now() - 30 * 86400, player = "Jake-Realm", itemID = 2, link = STUB.Link(2, "New") }
    L:Prune()
    check(G.loot["ancient"] == nil and G.loot["recent"] ~= nil, "loot: entries over a year old are dropped")
    G.loot["recent"] = nil
    L:Changed()
end

-- 0.16.5 design: Activity times, tile names, Wowdle's bars -----------------------------------
do
    local Home, Roster, P, W, UI = ns.Home, ns.Roster, ns.Profiles, ns.Wowdle, ns.UI
    local G = ns.db.guild
    -- a level-up seen live has its time; an offline member's (it happened earlier) has none
    Roster:ScanGuild()
    local on, off
    for _, m in ipairs(STUB.guild) do
        if m.online and m.level < 60 and not on then on = m end
        if not m.online and not off then off = m end
    end
    on = on or STUB.guild[3]
    local onLevel, offLevel = on.level, off.level
    G.players[on.name].level, G.players[off.name].level = on.level - 1, off.level - 1
    Roster:ScanGuild()
    local eOn, eOff
    for _, e in ipairs(G.feed) do
        if e.kind == "level" and e.name == on.name and not eOn then eOn = e end
        if e.kind == "level" and e.name == off.name and not eOff then eOff = e end
    end
    check(eOn and not eOn.away and eOff and eOff.away == true, "activity: a live level-up has its time, an offline member's doesn't")
    ns.Editor:ShowTab("home")
    Home.feedCard.offset = 0
    Home:Refresh()
    local shownOn, shownOff
    for _, row in ipairs(Home.feedCard.rows) do
        if row.item == eOn then shownOn = row.right:GetText() end
        if row.item == eOff then shownOff = row.right:GetText() end
    end
    check(shownOn == "now" and shownOff == "", "activity: shown as 'now' and as no time at all")
    -- the first read after logging in is all catch-up
    Roster.sessionScan = nil
    G.players[on.name].level = on.level - 1
    Roster:ScanGuild()
    check(G.feed[1].name == on.name and G.feed[1].away == true, "activity: what's found at login happened while we were away")

    -- Most played with: first names fit the tiles; a nickname stays as it is
    G.players["Zed Alpha"] = { inGuild = true, class = "MAGE", level = 60 }
    G.players["Wamuel Whacks"] = { inGuild = true, class = "ROGUE", level = 60 }
    local realTop, realContent = P.Top, P.Content
    P.Top = function() return { "Zed Alpha", "Wamuel Whacks" } end
    P.Content = function(self, who) if who == "Wamuel Whacks" then return { nick = "Wam the Great" } end return realContent(self, who) end
    ns.Editor:ShowTab("profiles")
    P:RefreshTop()
    local t1, t2 = P.topCard.tiles[1].name:GetText(), P.topCard.tiles[2].name:GetText()
    check(t1:find("Zed|r", 1, true) and not t1:find("Alpha", 1, true) and t2:find("Wam the Great", 1, true),
        "most played: a first name on the tile, a nickname whole")
    P.Top, P.Content = realTop, realContent
    G.players["Zed Alpha"], G.players["Wamuel Whacks"] = nil, nil
    ns.Attendance.keyCache = nil
    P:RefreshTop()

    -- Wowdle's stats bars wear the theme's accent, not a blue of their own
    ns.Editor:ShowTab("games")
    ns.Games:SetMode("wowdle")
    W:Refresh()
    local today = ns.db.games.wowdle.history[W:Current().day]
    local plain
    for i, b in ipairs(W.side.bars) do if i ~= today then plain = plain or b end end
    local c = plain.bar.__color
    check(c[1] == UI.ACCENT[1] and c[2] == UI.ACCENT[2] and c[3] == UI.ACCENT[3] and c[4] == W.BAR_ALPHA and W.BAR_BLUE == nil,
        "wowdle: the stats bars are the theme's accent")
    ns.Editor:ShowTab("home")
end

-- 0.16.5: group chat (Chat.lua) and the kudos pop-up --------------------------------------------
do
    local Chat, Sync, Roster, T, P, Home, UI = ns.Chat, ns.Sync, ns.Roster, ns.GroupToast, ns.Profiles, ns.Home, ns.UI
    local G = ns.db.guild
    local me = Sync:Me()
    local A, B, C, D = "Raider03-Realm", "Raider04-Realm", "Raider05-Realm", "Raider06-Realm"
    -- four guildies: A and B online with chat, C online on an old version, D offline with chat
    local savedGuild = {}
    for i, m in ipairs(STUB.guild) do savedGuild[i] = { m, m.online } end
    local function member(name, online)
        for _, m in ipairs(STUB.guild) do
            if m.name == name then m.online = online return end
        end
        table.insert(STUB.guild, { name = name, rankIndex = 2, level = 60, online = online, class = "MAGE" })
    end
    member(A, true) member(B, true) member(C, true) member(D, false)
    Roster:ScanGuild()
    local V = ns.Version
    local savedSeen, savedVersions = V.seen, ns.db.versions
    V.seen, V.dev, ns.db.versions = { [A] = "0.16.5", [B] = "0.17.0", [C] = "0.16.4" }, {}, { [D] = { v = "0.16.5", t = ns.Now() } }
    G.chats = nil
    wipe(Chat.off) wipe(Chat.picked)
    Chat.saidOff = nil
    T.notes = {}
    if T.frame then T.frame:Hide() end
    local function wire(others, text)
        local list = table.concat(others, ",")
        return "M" .. Sync.Enc(#list, 2) .. list .. text
    end
    local function incoming(from, others, text, channel)
        STUB.Fire("CHAT_MSG_ADDON", "PogRaid", "CAAAA" .. wire(others, text), channel or "WHISPER", from)
    end
    local function count(t) local n = 0 for _ in pairs(t or {}) do n = n + 1 end return n end
    local function logText(c, i) local l = c.log[i or #c.log] return l and l.text end

    -- who can be chatted with
    check(Chat:Enabled() and ns.db.settings.chat == true, "chat: on by default")
    check(ns.db.settings.chatWhispers == true and Chat:Whispers(), "whispers: kept in chats by default")
    ns.db.settings.chatWhispers = false -- (this block is the addon's own lines; whispers have the next one)
    check(Chat:CanChat(A) and Chat:CanChat(B) and not Chat:CanChat(C) and not Chat:CanChat(D) and not Chat:CanChat(me)
        and not Chat:CanChat("Stranger-Realm"), "chat: with guildies online on 0.16.5 or newer, nobody else")
    local buddies = Chat:Buddies()
    check(#buddies == 2 and buddies[1] == A and buddies[2] == B, "chat: the buddy list, in name order")
    V:Note(C, "0.16.5-dev")
    check(V.dev[C] == "0.16.5" and V.seen[C] == "0.16.4" and Chat:CanChat(C), "chat: a dev build counts as the version it's built on")
    V.dev = {}

    -- a chat is its people
    local key = Chat.Key({ B, me, A })
    check(key == Chat.Key({ me, A, B }) and Chat:Get({ A, B, me }) == nil, "chat: the same people in any order are one chat, none until made")
    STUB.sent, STUB.sounds, STUB.allowance = {}, {}, 10
    Chat:OpenWith({ A, D, A })
    local c = Chat.current
    check(Chat.frame:IsShown() and c and #c.members == 3 and c == Chat:Get({ D, A, me }) and count(G.chats) == 1
        and #Chat:Others(c) == 2, "chat: starting one opens the window on it (nobody twice)")
    check(Chat.input.__focus == true, "chat: opening a chat yourself is ready to type")

    -- sending: a whisper to everyone else who's online, carrying the others' names
    check(Chat:Send(c, "  hi |cffff0000all|r\n ") == true, "chat: sending a line")
    local m1 = STUB.sent[1]
    check(#STUB.sent == 1 and m1.channel == "WHISPER" and m1.target == "Raider03" and m1.text:sub(1, 1) == "C"
        and m1.text:sub(6) == wire({ A, D }, "hi |cffff0000all|r"), "chat: whispered addon to addon to who's online, tidied")
    check(#c.log == 1 and c.log[1].from == me and logText(c) == "hi |cffff0000all|r", "chat: our line in the log")
    local shown = Chat.log.__messages[#Chat.log.__messages]
    check(shown:find("Jake", 1, true) and shown:find("hi ||cffff0000all||r", 1, true), "chat: shown with its | escaped (no colours or links from a line)")
    check(Chat:Send(c, "   ") == false and Chat:Send(c, "") == false and #c.log == 1, "chat: nothing to send, nothing sent")
    local long = ("x"):rep(300)
    Chat:Send(c, long)
    check(#logText(c) == Chat.MAX_TEXT, "chat: a line is cut at the limit")
    local dchat = Chat:Get({ me, D }, true)
    STUB.sent = {}
    Chat:Send(dchat, "you there?")
    check(#STUB.sent == 0 and #dchat.log == 2 and dchat.log[2].sys and logText(dchat):find("Nobody in this chat is online", 1, true),
        "chat: nobody online to hear it says so, and nothing is whispered")
    Chat:Delete(dchat)
    check(Chat:Get({ me, D }) == nil, "chat: a chat can be deleted")

    -- receiving, with the window closed: unread, a sound and a pop-up
    Chat.frame:Hide()
    STUB.sounds = {}
    incoming(A, { me, D }, "on my way")
    local f = T.frame
    check(#c.log == 3 and c.log[3].from == A and logText(c) == "on my way" and c.unread == 1 and Chat:Unread() == 1,
        "chat: a line from someone in the chat lands in it, unread")
    check(f and f:IsShown() and f.note and f.text:GetText():find("Raider03", 1, true) and f.text:GetText():find("on my way", 1, true)
        and f.sub:GetText() == "Chat with Raider03, Raider06" and STUB.sounds[1] == SOUNDKIT.TELL_MESSAGE,
        "chat: a pop-up and a sound for a line we aren't looking at")
    STUB.Script(f, "OnClick", "LeftButton")
    check(not f:IsShown() and Chat.frame:IsShown() and Chat.current == c and c.unread == 0, "chat: clicking the pop-up opens that chat, read")
    -- with the chat open in front of us: just the line
    STUB.sounds = {}
    local before = #Chat.log.__messages
    incoming(A, { D, me }, "almost there")
    check(c.unread == 0 and not f:IsShown() and #STUB.sounds == 0 and #Chat.log.__messages == before + 1
        and Chat.log.__messages[before + 1]:find("almost there", 1, true), "chat: a line in the open chat just appears")
    -- a new set of people is a new chat; one to one says "Click to reply"
    incoming(B, { me }, "psst ||x")
    local bc = Chat:Get({ me, B })
    check(bc and bc ~= c and bc.unread == 1 and f:IsShown() and f.sub:GetText() == "Click to reply"
        and f.text:GetText():find("psst ||||x", 1, true), "chat: a line from someone else starts their chat, the pop-up escaped too")
    STUB.Script(f, "OnClick", "RightButton")
    check(not f:IsShown() and bc.unread == 1 and Chat.current == c, "chat: right-click dismisses the pop-up, the chat stays unread")

    -- a long line arrives in chunks
    local names = {}
    for i = 1, 6 do names[i] = ("Somebody Withaverylongsurname%d-Realm"):format(i) end
    names[7] = me
    local big = wire(names, ("y"):rep(200))
    STUB.sent, STUB.allowance = {}, 10
    ns.Comm.SendChunked("C", big, "WHISPER", "Jake")
    check(#STUB.sent > 1, "chat: (a full chat with a long line takes more than one message)")
    STUB.Deliver(B)
    local members = { B }
    for _, n in ipairs(names) do members[#members + 1] = n end
    local bigChat = Chat:Get(members)
    check(bigChat and #bigChat.members == 8 and logText(bigChat) == ("y"):rep(200), "chat: put back together from its chunks")
    Chat:Delete(bigChat)

    -- what is turned away
    local n0 = count(G.chats)
    local function ignored(from, others, text, channel)
        local lines = #c.log + #bc.log
        incoming(from, others, text, channel)
        return count(G.chats) == n0 and #c.log + #bc.log == lines
    end
    check(ignored("Stranger-Realm", { me }, "hi"), "chat: not from someone outside the guild")
    check(ignored(A, { D }, "hi") and ignored(A, { "Jakey-Realm" }, "hi"), "chat: not a chat we aren't in")
    check(ignored(A, { me, D }, "hi", "GUILD") and ignored(A, { me, D }, "hi", "RAID"), "chat: only by whisper")
    check(ignored(A, { me, D, D }, "hi") and ignored(A, { me, A }, "hi"), "chat: nobody in it twice")
    check(ignored(A, { me, D }, "   ") and ignored(A, { me, D }, ""), "chat: not an empty line")
    local nine = { me }
    for i = 1, 8 do nine[#nine + 1] = "X" .. i .. "-Realm" end
    check(ignored(A, nine, "hi"), "chat: not more people than a chat holds")
    STUB.Fire("CHAT_MSG_ADDON", "PogRaid", "CAAAAM!!junk", "WHISPER", A)
    STUB.Fire("CHAT_MSG_ADDON", "PogRaid", "CAAAAMzz" .. me, "WHISPER", A)
    STUB.Fire("CHAT_MSG_ADDON", "PogRaid", "CAAAAQ", "WHISPER", A)
    STUB.Fire("CHAT_MSG_ADDON", "PogRaid", "CAAAA", "WHISPER", A)
    check(count(G.chats) == n0, "chat: junk is ignored")
    incoming(A, { me, D }, "line1\nline2\tend")
    check(logText(c) == "line1 line2 end", "chat: control characters become spaces")
    STUB.Fire("CHAT_MSG_ADDON", "PogRaid", "CAAAA" .. wire({ me, D }, "echo"), "WHISPER", "Jake-Realm")
    check(logText(c) == "line1 line2 end", "chat: our own echo is ignored")

    -- the list on the left: just our chats (newest first, unread counted), New chat under them (Jake:
    -- everyone online used to be listed there too, which read as a muddle)
    Chat.current = c
    Chat:Refresh()
    local rows = Chat.left.rows
    check(rows[1].item.chat == c and rows[1].sel:IsShown() and rows[2].item.chat == bc and rows[2].right:GetText() == "1"
        and not rows[2].sel:IsShown() and not rows[3]:IsShown(), "chat: the list is our chats and nothing else, the open one marked, unread counted")
    -- New chat: the right card becomes a picker of who's online
    local pk = Chat.picker
    check(not pk:IsShown() and Chat.newBtn.label:GetText() == "New chat" and Chat.log:IsShown() and not Chat.picking, "chat: New chat under the list")
    STUB.Script(Chat.newBtn, "OnClick")
    check(Chat.picking and pk:IsShown() and not Chat.log:IsShown() and not Chat.input:IsShown() and Chat.pane.with:GetText() == "New chat"
        and pk.search.__focus and not rows[1].sel:IsShown() and Chat.newBtn.selected == true,
        "chat: New chat puts the picker where the open chat was, ready to type a name")
    check(pk.rows[1].item == A and pk.rows[2].item == B and not pk.rows[3]:IsShown() and pk.rows[1].right:GetText() == ""
        and not pk.start:IsEnabled() and pk.start.label:GetText() == "Start chat" and pk.hint:GetText() == "Pick one person, or several for a group."
        and pk.search.ghost:IsShown(), "chat: it lists who's online with chat, and Start chat waits for a pick")
    STUB.Script(pk.rows[1], "OnClick")
    STUB.Script(pk.rows[2], "OnClick")
    check(Chat.picked[A] and Chat.picked[B] and pk.rows[1].sel:IsShown() and pk.start:IsEnabled()
        and pk.start.label:GetText() == "Start chat (2)" and pk.hint:GetText() == "", "chat: clicking people picks them")
    STUB.Script(pk.rows[2], "OnClick")
    check(not Chat.picked[B] and not pk.rows[2].sel:IsShown() and pk.start.label:GetText() == "Start chat", "chat: clicking again unpicks")
    -- a line for the chat under the picker is unread until we're back in it
    incoming(A, { D, me }, "under the picker")
    check(c.unread == 1 and T.frame:IsShown(), "chat: a line for the chat behind the picker counts as unread")
    T.notes = {}
    T.frame:Hide()
    STUB.Script(pk.cancel, "OnClick")
    check(not Chat.picking and not pk:IsShown() and Chat.log:IsShown() and Chat.input:IsShown() and count(Chat.picked) == 0
        and Chat.pane.with:GetText():find("Raider03", 1, true) and c.unread == 0 and rows[1].sel:IsShown() and not Chat.newBtn.selected
        and not pk.search.__focus, "chat: Cancel goes back to the open chat (now read)")
    check(Chat.log.__messages[#Chat.log.__messages]:find("under the picker", 1, true) and #Chat.log.__messages == #c.log,
        "chat: with everything that arrived meanwhile, once")
    -- typing a name narrows the list; Enter with one name left opens that chat
    STUB.Script(Chat.newBtn, "OnClick")
    pk.search:SetText("RAIDER04")
    check(pk.rows[1].item == B and not pk.rows[2]:IsShown() and not pk.search.ghost:IsShown() and not pk.empty:IsShown(), "chat: typing narrows the list")
    pk.search:SetText("zzz")
    check(not pk.rows[1]:IsShown() and pk.empty:IsShown() and pk.empty:GetText() == "Nobody online matches that." and pk.hint:GetText() == "",
        "chat: and says so when nobody matches")
    STUB.Script(pk.search, "OnEnterPressed")
    check(Chat.picking and Chat.current == c, "chat: Enter with nobody to pick does nothing")
    pk.search:SetText("raider0")
    STUB.Script(pk.search, "OnEnterPressed")
    check(Chat.picking, "chat: nor with more than one name left")
    pk.search:SetText("raider04")
    STUB.Script(pk.start, "OnClick")
    check(Chat.picking and Chat.current == c, "chat: the Start chat button wants a pick (a lone match is Enter's shortcut)")
    pk.search:SetText("  raider04 ")
    STUB.Script(pk.search, "OnEnterPressed")
    check(not Chat.picking and Chat.current == bc and bc.unread == 0 and not pk.search.__focus and Chat.input.__focus,
        "chat: Enter with one name left opens the chat with them")
    bc.unread = 1
    -- New chat again starts clean; clicking it a second time is Cancel
    Chat.picked[A] = true -- (a pick left over from somewhere)
    STUB.Script(Chat.newBtn, "OnClick")
    check(pk.search:GetText() == "" and pk.rows[1].item == A and pk.rows[2].item == B and count(Chat.picked) == 0, "chat: the picker starts clean each time")
    STUB.Script(Chat.newBtn, "OnClick")
    check(not Chat.picking and Chat.log:IsShown(), "chat: clicking New chat again closes the picker")
    -- clicking a chat on the left takes over from the picker
    STUB.Script(Chat.newBtn, "OnClick")
    STUB.Script(pk.rows[1], "OnClick")
    STUB.Script(rows[1], "OnClick", "LeftButton")
    check(not Chat.picking and Chat.current == rows[1].item.chat and count(Chat.picked) == 0 and Chat.log:IsShown(), "chat: opening a chat closes the picker")
    Chat.current = c
    bc.unread = 1
    -- several people: a group chat
    STUB.Script(Chat.newBtn, "OnClick")
    STUB.Script(pk.rows[1], "OnClick")
    STUB.Script(pk.rows[2], "OnClick")
    STUB.Script(pk.start, "OnClick")
    local group = Chat:Get({ me, A, B })
    check(group and Chat.current == group and count(Chat.picked) == 0 and not Chat.picking and not pk:IsShown() and Chat.log:IsShown()
        and Chat.pane.with:GetText():find("Raider03", 1, true)
        and Chat.pane.with:GetText():find("Raider04", 1, true), "chat: Start chat opens the chat with the people picked")
    STUB.sent, STUB.allowance = {}, 10
    STUB.Script(Chat.input, "OnEnterPressed")
    check(#STUB.sent == 0, "chat: Enter on an empty box sends nothing")
    STUB.now = STUB.now + 1
    Chat.input:SetText("pull in 5")
    STUB.Script(Chat.input, "OnEnterPressed")
    check(#STUB.sent == 2 and STUB.sent[1].target == "Raider03" and STUB.sent[2].target == "Raider04"
        and STUB.sent[2].text:sub(6) == wire({ A, B }, "pull in 5") and Chat.input:GetText() == "", "chat: Enter sends to everyone and clears the box")
    Chat:Refresh()
    check(rows[1].item.chat == group, "chat: the chat with the newest line is on top")
    -- clicking a chat opens it; right-click offers to delete it
    STUB.Script(rows[3], "OnClick", "LeftButton")
    check(Chat.current == rows[3].item.chat and Chat.current.unread == 0, "chat: clicking a chat opens it")
    local menu
    local realMenu = UI.ShowMenu
    UI.ShowMenu = function(_, e) menu = e end
    Chat:Refresh()
    STUB.Script(rows[1], "OnClick", "RightButton")
    local function entry(text)
        for _, e in ipairs(menu or {}) do if e.text == text then return e end end
    end
    check(menu and menu[1].header and menu[#menu].text == "Delete chat", "chat: right-click a chat to delete it")
    local doomed = rows[1].item.chat
    entry("Delete chat").func()
    check(G.chats[doomed.key] == nil and Chat.current ~= doomed, "chat: and it's gone")
    UI.ShowMenu = realMenu

    -- the window: two cards side by side inside it, the input inside the right one
    local L = Chat.layout
    local fl, ft, fw, fh = STUB.rect(Chat.frame)
    local ll, lt, lw, lh = STUB.rect(Chat.left)
    local pl, pt, pw, ph = STUB.rect(Chat.pane)
    check(fw == L.W and fh == L.H and near(ll - fl, 10) and near(pl - (ll + lw), 8) and near((fl + fw) - (pl + pw), 10)
        and near(lt, pt) and near(lh, ph) and near((lt - lh) - (ft - fh), 10), "chat window: two cards, 10px in from the edges, 8px apart")
    local il, it, iw, ih = STUB.rect(Chat.input)
    local gl, gt, gw, gh = STUB.rect(Chat.log)
    check(near(il - pl, 8) and near((pl + pw) - (il + iw), 8) and near((it - ih) - (pt - ph), 8) and gt - gh >= it + 6
        and near(gl - pl, 10) and near((pl + pw) - (gl + gw), 10), "chat window: the line box along the bottom, the log above it")
    local rl, rt, rw, rh = STUB.rect(rows[#rows])
    local bl, bt, bw, bh = STUB.rect(Chat.newBtn)
    check(rt - rh >= bt + 4 and near((bt - bh) - (lt - lh), 8) and near((bl + bw / 2), ll + lw / 2), "chat window: the list ends above New chat")
    -- the picker, in the right card: search under the heading, the names, then the hint, Cancel and Start chat along the bottom
    local sl, st, sw, sh = STUB.rect(pk.search)
    local _, p1t = STUB.rect(pk.rows[1])
    local _, pnt, _, pnh = STUB.rect(pk.rows[#pk.rows])
    local xl, xt, xw, xh = STUB.rect(pk.start)
    local cl2, ct2, cw2, ch2 = STUB.rect(pk.cancel)
    local hl2, ht2, hw2, hh2 = STUB.rect(pk.hint)
    check(near(sl - pl, 8) and near((pl + pw) - (sl + sw), 8) and near(pt - st, 32) and near((st - sh) - p1t, 6) and near(pt - p1t, L.PICK_TOP)
        and #pk.rows == L.PICK_ROWS, "picker: the search box under the heading, the names 6px under it")
    check(near((pl + pw) - (xl + xw), 8) and near((xt - xh) - (pt - ph), 8) and near(xl - (cl2 + cw2), 6) and near(ct2 - ch2 / 2, xt - xh / 2)
        and ch2 == xh and pnt - pnh >= xt + 6, "picker: Start chat in the corner, Cancel 6px left of it, the names ending above them")
    check(near(hl2 - pl, 10) and near((ht2 - hh2) - (pt - ph), 8) and hl2 + hw2 <= cl2 - 8 + 0.5 and hw2 == L.PICK_HINT_W and hw2 >= 120,
        "picker: the hint in the bottom corner, clear of Cancel")
    local found
    for _, n in ipairs(UISpecialFrames) do if n == "PogRaidChat" then found = true end end
    check(found, "chat window: Esc closes it")

    -- a fight takes the keyboard back
    Chat.input:SetFocus()
    STUB.Fire("PLAYER_REGEN_DISABLED")
    check(not Chat.input.__focus, "chat: starting a fight takes the keyboard off the line box")
    STUB.Fire("PLAYER_REGEN_ENABLED")

    -- history is kept short
    local hc = Chat:Get({ me, A }, true)
    for i = 1, Chat.KEEP_LINES + 20 do incoming(A, { me }, "n" .. i) end
    check(#hc.log == Chat.KEEP_LINES and logText(hc) == "n" .. (Chat.KEEP_LINES + 20) and logText(hc, 1) == "n21", "chat: a chat keeps its newest lines")
    T.notes = {}
    T.frame:Hide()
    Chat.current = nil
    Chat:Refresh()
    local savedNow = STUB.now
    for i = 1, Chat.KEEP_CHATS + 5 do
        STUB.now = STUB.now + 1
        Chat:Get({ me, "Old" .. i .. "-Realm" }, true)
    end
    check(count(G.chats) == Chat.KEEP_CHATS and Chat:Get({ me, "Old1-Realm" }) == nil
        and Chat:Get({ me, "Old" .. (Chat.KEEP_CHATS + 5) .. "-Realm" }), "chat: only the most recent chats are kept")
    STUB.now = savedNow
    for i = 1, Chat.KEEP_CHATS + 5 do G.chats[Chat.Key({ me, "Old" .. i .. "-Realm" })] = nil end

    -- they have chat turned off: we're told once, and stop whispering them
    local ac = Chat:Get({ me, A }, true)
    local lines = #ac.log
    STUB.Fire("CHAT_MSG_ADDON", "PogRaid", "CAAAAN", "WHISPER", A)
    check(Chat.off[A] and #ac.log == lines + 1 and ac.log[#ac.log].sys and logText(ac) == "Raider03 has chat turned off."
        and not Chat:CanChat(A), "chat: someone with chat off says so, once, and leaves the buddy list")
    STUB.Fire("CHAT_MSG_ADDON", "PogRaid", "CAAAAN", "WHISPER", A)
    check(#ac.log == lines + 1, "chat: (said once)")
    STUB.sent = {}
    Chat:Send(ac, "hello?")
    check(#STUB.sent == 0 and logText(ac) == "Not sent: Raider03 has chat turned off.", "chat: and isn't whispered again (the line says why)")
    incoming(A, { me }, "turned it back on")
    check(not Chat.off[A] and Chat:CanChat(A), "chat: until they write, which means it's back on")

    -- turned off here (Settings): the window goes, lines are turned away with a note back
    ns.Editor:ShowTab("settings")
    local checks = ns.Settings.checks
    check(#checks == 11 and checks[7].label:GetText() == "Kudos pop-ups" and checks[8].label:GetText() == "Group chat"
        and checks[9].label:GetText() == "Level-up pop-ups" and checks[7].checked and checks[8].checked and checks[9].checked,
        "settings: Kudos pop-ups, Group chat and Level-up pop-ups, on by default")
    check(checks[10].label:GetText() == "Open Games on flight paths" and not checks[10].checked and ns.db.settings.gamesOnFlight == false,
        "settings: Open Games on flight paths, off unless ticked")
    local _, gtop, _, gh2 = STUB.rect(ns.Settings.general)
    local _, c8t, _, c8h = STUB.rect(checks[8])
    local _, c9t, _, c9h = STUB.rect(checks[9])
    local _, c10t, _, c10h = STUB.rect(checks[10])
    local _, tbt, _, tbh = STUB.rect(ns.Settings.themeBtn)
    local _, ot, _, oh = STUB.rect(ns.Settings.officers)
    local _, r9t = STUB.rect(ns.Settings.officers.ranks[9])
    local _, r10t, _, r10h = STUB.rect(ns.Settings.officers.ranks[10])
    -- (0.18.0: eleven checks; the rows of both cards sit 21px apart so ten officer ranks still fit)
    local _, c11t, _, c11h = STUB.rect(checks[11])
    check(gh2 == 323 and near(c8t - c9t, 21) and near(c9t - c10t, 21) and near(c10t - c11t, 21) and c10h == 21 and c11h == 21
        and tbt <= c11t - c11h
        and near((tbt - tbh - 26) - (gtop - gh2), 12) and near(gtop - gh2 - ot, 8) and near(r9t - r10t, 21) and r10t - r10h >= ot - oh + 8,
        "settings: eleven checks, the theme and Reload fit the card, ten officer ranks under it")
    Chat:Open()
    STUB.Script(checks[8], "OnClick")
    check(ns.db.settings.chat == false and not Chat:Enabled() and not Chat.frame:IsShown() and #Chat:Buddies() == 0,
        "settings: Group chat off closes the window")
    STUB.sent, STUB.printed, STUB.allowance = {}, {}, 10
    lines = #ac.log
    incoming(A, { me }, "anyone home")
    check(#ac.log == lines and #STUB.sent == 1 and STUB.sent[1].text:sub(6) == "N" and STUB.sent[1].target == "Raider03"
        and STUB.sent[1].channel == "WHISPER", "chat off: a line is turned away, and its sender told")
    incoming(A, { me }, "hello??")
    check(#STUB.sent == 1, "chat off: told once a minute at most")
    STUB.now = STUB.now + 61
    incoming(A, { me }, "still there?")
    check(#STUB.sent == 2, "chat off: (and again after a minute)")
    check(Chat:Send(ac, "x") == false, "chat off: nothing can be sent")
    SlashCmdList.POGRAID("chat")
    check(not Chat.frame:IsShown() and printedContains("group chat is turned off in Settings"), "chat off: /pog chat says where to turn it on")
    ns.Editor:ShowTab("home")
    Home:Refresh()
    local cc = Home.chatsCard
    check(Home.onlineCard.chat == nil and cc.empty:IsShown() and cc.empty:GetText() == "chat is turned off in Settings" and not cc.cta:IsShown()
        and not cc.new:IsShown() and not cc.rows[1]:IsShown(), "chat off: Home's Chats card says so, with nothing to click")
    ns.Editor:ShowTab("settings")
    STUB.Script(checks[8], "OnClick")
    check(Chat:Enabled() and ns.db.settings.chat == true, "settings: and on again")

    -- Home: a Chats card under the message board (0.16.8, Jake): our newest chats, what's unread, a way to start one;
    -- and Chat in a guildie's menu
    ns.Editor:ShowTab("home")
    for _, ch in pairs(G.chats) do ch.unread = 0 end
    Chat.frame:Hide()
    STUB.now = STUB.now + 180
    incoming(B, { me }, "you up?")
    T.notes = {}
    T.frame:Hide()
    local bchat = Chat:Get({ me, B })
    check(cc:IsShown() and cc.title:GetText() == "Chats" and cc.rows[1].item == bchat and cc.rows[1].right:GetText() == "1"
        and cc.rows[1].right.__textColor[1] == UI.ACCENT[1] and cc.rows[1].text:GetText():find("Raider04", 1, true)
        and cc.rows[1].text:GetText():find("you up?", 1, true) and cc.rows[1].pic:GetTexture() == Chat:Picture(bchat)
        and Chat:Picture(bchat) == ns.Profiles:Portrait(B), "home: the Chats card has the newest chat on top: who, their last line, what's unread")
    check(cc.rows[2]:IsShown() and cc.rows[2].item ~= bchat and cc.rows[2].right:GetText():match("^%d+[mh]$") and cc.rows[2].right.__textColor[1] == 0.5
        and cc.new:IsShown() and cc.new.label:GetText() == "New chat" and not cc.cta:IsShown() and not cc.empty:IsShown(),
        "home: a read chat shows when it last spoke; New chat in the heading")
    local raised = Chat.frame.__raised or 0
    STUB.Script(cc.rows[1], "OnClick", "LeftButton")
    check(Chat.frame:IsShown() and Chat.current == bchat and bchat.unread == 0 and cc.rows[1].right:GetText() == "now"
        and Chat.input.__focus, "home: clicking a chat opens it, read")
    -- in front of the main window, which is open (it's where the button is) and comes forward on every click:
    -- on its layer the chat opened behind it and the button seemed to do nothing (Jake, 0.16.5)
    local STRATA = { BACKGROUND = 1, LOW = 2, MEDIUM = 3, HIGH = 4, DIALOG = 5, FULLSCREEN = 6, FULLSCREEN_DIALOG = 7, TOOLTIP = 8 }
    local main = ns.Editor.frame
    check(main:IsShown() and main.__toplevel and STRATA[Chat.frame.__strata] > STRATA[main.__strata]
        and STRATA[Chat.frame.__strata] < STRATA.FULLSCREEN_DIALOG,
        "chat window: a layer above the main window (and under our menus)")
    check(Chat.frame.__toplevel == true and Chat.frame.__raised == raised + 1, "chat window: opening it brings it to the front")
    STUB.sent, STUB.allowance = {}, 10
    Chat:Send(bchat, "on || my way")
    check(cc.rows[1].text:GetText():find("You: on |||| my way", 1, true), "home: our own last line says You (and stays escaped)")
    Chat.frame:Hide()
    STUB.Script(cc.new, "OnClick")
    check(Chat.frame:IsShown() and Chat.picking and Chat.picker:IsShown() and Chat.picker.search.__focus, "home: New chat opens the window on its picker")
    STUB.Script(cc.new, "OnClick")
    check(Chat.picking, "home: (again leaves the picker up)")
    STUB.Script(Chat.picker.cancel, "OnClick")
    Chat.frame:Hide()
    local function menuFor(name)
        menu = nil
        UI.ShowMenu = function(_, e) menu = e end
        for off = 0, #Home:MemberList() do
            Home.onlineCard.offset = off
            Home:Refresh()
            for _, row in ipairs(Home.onlineCard.rows) do
                if row.item == name and row:IsShown() and not menu then STUB.Script(row, "OnClick", "RightButton") end
            end
            if menu then break end
        end
        Home.onlineCard.offset = 0
        UI.ShowMenu = realMenu
        local texts = {}
        for i, e in ipairs(menu or {}) do texts[i] = e.text end
        return table.concat(texts, "|")
    end
    local withChat, without = menuFor(A), menuFor(C)
    check(withChat:find("|Chat|", 1, true) and withChat:find("Whisper|Chat|Invite to group", 1, true) and not without:find("Chat", 1, true),
        "home: Chat in the menu of a guildie who has it, under Whisper")
    menuFor(A)
    for _, e in ipairs(menu) do if e.text == "Chat" then e.func() end end
    check(Chat.frame:IsShown() and Chat.current == Chat:Get({ me, A }), "home: which opens the chat with them")

    -- /pog chat, and the practice chat
    SlashCmdList.POGRAID("chat")
    check(not Chat.frame:IsShown(), "chat: /pog chat closes the window")
    SlashCmdList.POGRAID("chat")
    check(Chat.frame:IsShown(), "chat: and opens it")
    G.chats = nil
    Chat.current = nil
    STUB.sent, STUB.timers = {}, {}
    SlashCmdList.POGRAID("chat test")
    local tc = Chat.current
    check(tc and tc.test and #tc.members == 2 and tc.log[1].sys and tc.log[2].from == Chat:Others(tc)[1]
        and logText(tc) == Chat.TEST_LINES[1], "practice chat: /pog chat test opens one that says hello")
    member(Chat:Others(tc)[1], true) -- (online, so a real chat would whisper them)
    Roster:ScanGuild()
    STUB.sent, STUB.timers, STUB.allowance = {}, {}, 10
    Chat:Send(tc, "testing")
    Chat.frame:Hide()
    STUB.sounds = {}
    T.frame:Hide()
    STUB.Advance(Chat.TEST_DELAY)
    check(#STUB.sent == 0 and #tc.log == 4 and logText(tc) == Chat.TEST_LINES[2] and tc.unread == 1 and T.frame:IsShown()
        and STUB.sounds[1] == SOUNDKIT.TELL_MESSAGE, "practice chat: it answers after a moment (pop-up and all), and nothing is sent to anyone")
    T.frame:Hide()
    local other = Chat:Others(tc)[1]
    V.seen[other] = "0.16.5"
    incoming(other, { me }, "a real line")
    check(tc.test == nil and logText(tc) == "a real line", "practice chat: a real line from them makes it a real chat")
    STUB.sent, STUB.allowance = {}, 10
    member(other, true)
    Roster:ScanGuild()
    Chat:Send(tc, "real reply")
    check(#STUB.sent == 1, "practice chat: (which is whispered)")
    SlashCmdList.POGRAID("chat test")
    check(Chat.current ~= tc and Chat.current.test, "practice chat: a new one is with someone we have no chat with")
    local again, notes = Chat.current, 0
    SlashCmdList.POGRAID("chat test")
    for _, l in ipairs(again.log) do if l.sys then notes = notes + 1 end end
    check(Chat.current == again and notes == 1 and logText(again) == Chat.TEST_LINES[2], "practice chat: asking again carries the same one on, its note said once")
    wipe(Chat.off)
    V.seen = {}
    Chat:Refresh()
    STUB.Script(Chat.newBtn, "OnClick")
    check(not pk.rows[1]:IsShown() and pk.empty:IsShown() and pk.empty:GetText() == "Nobody online has Pog Guild Tools 0.16.5 or newer."
        and pk.hint:GetText() == "" and not pk.start:IsEnabled(), "chat: with nobody to chat with the picker says so")
    STUB.Script(pk.cancel, "OnClick")
    G.chats = nil
    Chat.current = nil
    Chat:Refresh()
    ns.Editor:ShowTab("home")
    Home:RefreshChats()
    local cl, ct, cw, ch = STUB.rect(cc)
    local el, et, ew, eh = STUB.rect(cc.empty)
    local tl, tt, tw, th = STUB.rect(cc.cta)
    check(cc.empty:IsShown() and cc.empty:GetText() == "no chats atm" and cc.cta:IsShown() and cc.cta.label:GetText() == "Start a chat"
        and not cc.new:IsShown() and not cc.rows[1]:IsShown(), "home: with no chats the card offers to start one")
    check(near(ct - et, 38) and near(tl + tw / 2, cl + cw / 2) and tt < et and (tt - th) - (ct - ch) >= 8 and th == 24,
        "home: the line and its button sit inside the card")
    Chat.frame:Hide()
    STUB.Script(cc.cta, "OnClick")
    check(Chat.frame:IsShown() and Chat.picking, "home: Start a chat opens the picker")
    STUB.Script(Chat.picker.cancel, "OnClick")
    check(Chat.left.rows[1].item.head == "No chats yet" and not Chat.left.rows[1]:IsEnabled() and not Chat.left.rows[2]:IsShown()
        and Chat.pane.empty:IsShown() and Chat.pane.empty:GetText() == "Click New chat to message someone." and not Chat.log:IsShown(),
        "chat: with no chats the list says so, and the card says where to start")
    G.chats = nil
    Chat.current = nil
    Chat.frame:Hide()

    -- the pop-up takes notes one at a time, and waits out a fight
    T.notes = {}
    T.frame:Hide()
    local clicked
    T:Note({ icon = 1, text = "first", sub = "one", onClick = function() clicked = "first" end })
    T:Note({ icon = 2, text = "second", sub = "two" })
    f = T.frame
    check(f:IsShown() and f.text:GetText() == "first" and f.sub:GetText() == "one" and f.icon:GetTexture() == 1 and #T.notes == 1
        and f:GetAlpha() == 0, "notes: one at a time, fading in")
    T:Step(0.5)
    T:Step(T.SHOW + 5)
    check(f:IsShown() and f.text:GetText() == "second" and #T.notes == 0 and clicked == nil, "notes: the next one follows when the first fades")
    STUB.Script(f, "OnClick", "LeftButton")
    check(not f:IsShown(), "notes: a note with nothing to open just closes")
    T:Note({ text = "third", onClick = function() clicked = "third" end })
    STUB.Script(f, "OnClick", "LeftButton")
    check(clicked == "third" and not f:IsShown(), "notes: clicking one runs what it's for")
    -- a fight doesn't hold a pop-up back (Jake: "let's not block any of these popups for combat. theyre unintrusive imo")
    STUB.combat = true
    T:Note({ text = "in a fight" })
    check(f:IsShown() and f.text:GetText() == "in a fight" and #T.notes == 0, "notes: one pops up in a fight too")
    f:Hide()
    do
        local now = ns.Now()
        local rec = { id = "Fight-1-1", author = "Raider02-Realm", t = now, exp = now + 1800, what = "Deadmines" }
        T:Consider(rec)
        check(f:IsShown() and f.id == "Fight-1-1", "notes: and a guildie's new group")
        f:Hide()
        ns.db.settings.groupToasts = false
        T:Consider({ id = "Fight-1-2", author = "Raider02-Realm", t = now, exp = now + 1800, what = "Deadmines" })
        check(not f:IsShown(), "notes: (not with group pop-ups turned off)")
        ns.db.settings.groupToasts = nil
    end
    STUB.combat = false
    T:Note({ text = "after" })
    check(f:IsShown() and f.text:GetText() == "after", "notes: (and out of one)")
    for i = 1, T.MAX_NOTES + 3 do T:Note({ text = "n" .. i }) end
    check(#T.notes == T.MAX_NOTES and T.notes[1].text == "n4", "notes: only the newest few wait")
    T.notes = {}
    -- a new group takes the pop-up over; the note's click no longer applies
    f:Hide()
    T:Note({ text = "note", onClick = function() clicked = "note" end })
    check(f:IsShown() and f.note ~= nil, "notes: (a note is up)")
    local now = ns.Now()
    Sync:Apply(Sync.collections.lfg, { id = "lfg-chat-test", rev = now, by = B, author = B, t = now, what = "Stratholme", need = "tank", exp = now + 2700, size = 1, max = 5 })
    check(f:IsShown() and f.note == nil and f.id == "lfg-chat-test" and f.text:GetText():find("Stratholme", 1, true), "notes: a new group shows over a note")
    STUB.Script(f, "OnClick", "RightButton")
    ns.Social.requested["lfg-chat-test"] = nil
    Sync:Store("lfg")["lfg-chat-test"] = nil
    Sync.index = nil

    -- several at once, one above the other (Jake: "can we make them show more at the same time for all users?")
    -- (a function of its own: this one is at Lua's limit of 200 locals)
    ;(function()
        T.STACK = 3
        T.notes = {}
        for _, x in ipairs(T.frames) do x:Hide() end
        local hit
        for i = 1, 5 do T:Note({ text = "s" .. i, onClick = function() hit = i end }) end
        local a, b, c = T.frames[1], T.frames[2], T.frames[3]
        check(#T.frames == 3 and a == T.frame and a:IsShown() and b:IsShown() and c:IsShown() and a.text:GetText() == "s1" and b.text:GetText() == "s2"
            and c.text:GetText() == "s3" and #T.notes == 2 and T.notes[1].text == "s4", "stack: three notes are up at once, and the rest wait")
        local al, at, aw, ah = STUB.rect(a)
        local bl, bt, bw, bh = STUB.rect(b)
        local cl, ct, _, ch = STUB.rect(c)
        check(al == bl and bl == cl and ah == 50 and (bt - bh) - at == T.GAP and (ct - ch) - bt == T.GAP, "stack: one above the other, the oldest at the bottom, 4 apart")
        check(a ~= b and b ~= c and a ~= c and b:GetAlpha() == 0 and c:GetAlpha() == 0,"stack: (each its own pop-up, fading in)")
        -- each keeps its own time
        STUB.Script(a, "OnUpdate", 0.5)
        check(a:GetAlpha() == 1 and b:GetAlpha() == 0 and b.age == 0, "stack: each fades on its own clock")
        -- the bottom one goes: the others drop down, and a waiting note takes the free one, on top
        STUB.Script(a, "OnClick", "RightButton")
        local bl2, bt2 = STUB.rect(b)
        local _, ct2, _, ch2 = STUB.rect(c)
        local _, at2, _, ah2 = STUB.rect(a)
        check(a:IsShown() and a.text:GetText() == "s4" and #T.notes == 1 and bl2 == al and bt2 == at and (ct2 - ch2) - bt2 == T.GAP
            and (at2 - ah2) - ct2 == T.GAP, "stack: when one goes the rest drop into its place and the next note comes in on top")
        -- a click is that pop-up's own
        STUB.Script(c, "OnClick", "LeftButton")
        check(hit == 3 and c:IsShown() and c.text:GetText() == "s5" and #T.notes == 0, "stack: clicking one runs that one's click")
        -- a new group doesn't wait: it takes the oldest one's place
        local now = ns.Now()
        Sync:Apply(Sync.collections.lfg, { id = "lfg-stack-test", rev = now, by = B, author = B, t = now, what = "Scholomance", exp = now + 2700 })
        check(b.id == "lfg-stack-test" and b.note == nil and b:IsShown() and a.text:GetText() == "s4" and c.text:GetText() == "s5",
            "stack: with all three up a new group takes the oldest one's place")
        local _, bt3, _, bh3 = STUB.rect(b)
        local _, ct3 = STUB.rect(c)
        check((bt3 - bh3) - ct3 == T.GAP, "stack: and sits on top as the newest")
        -- hidden any other way, the rest still close up
        a:Hide()
        local _, ct4, _, ch4 = STUB.rect(c)
        check(ct4 - ch4 == at - ah, "stack: (however one goes, the rest close up)")
        -- a taller one (two lines) keeps the gap
        for _, x in ipairs(T.frames) do x:Hide() end
        T:Note({ text = ("a long line that has to wrap onto a second one "):rep(3) })
        T:Note({ text = "short" })
        local _, t1 = STUB.rect(T.frames[1])
        local _, t2, _, h2 = STUB.rect(T.frames[2])
        check(T.frames[1].two and T.frames[1]:GetHeight() == 64 and (t2 - h2) - t1 == T.GAP, "stack: a two-line one below keeps the same gap")
        for _, x in ipairs(T.frames) do x:Hide() end
        ns.Social.requested["lfg-stack-test"] = nil
        Sync:Store("lfg")["lfg-stack-test"] = nil
        Sync.index = nil
        T.STACK = 1
    end)()

    -- kudos for us: a pop-up, once per kudos
    local week = P.Week()
    local guild = Sync:GuildName()
    local rev = now
    local function kudos(from, to, kind, n, wk, msg, quiet)
        rev = rev + 1
        return Sync:Apply(Sync.collections.kudos, { id = from .. ":" .. kind .. ":" .. to, rev = rev, by = from, author = from, t = now,
            to = to, kind = kind, n = n, wk = wk or week, msg = msg or "Thanks for the run" }, quiet)
    end
    G.kudosSeen = nil
    T.notes = {}
    f:Hide()
    STUB.sounds = {}
    check(ns.db.settings.kudosToasts == true, "kudos pop-up: on by default")
    check(kudos(C, me, 2, 1, week, "Never ||died once") and f:IsShown() and f.note
        and f.text:GetText():find("Raider05", 1, true) and f.text:GetText():find("gave you kudos: Great tank", 1, true)
        and f.sub:GetText() == '"Never ||||died once"' and f.icon:GetTexture() == P.KUDOS[2][1] and STUB.sounds[1] == SOUNDKIT.IG_QUEST_LIST_COMPLETE
        and G.kudosSeen[C .. ":2:" .. me] == 1, "kudos pop-up: a guildie's kudos for us pops up with its message")
    ns.Editor:ShowTab("home")
    STUB.Script(f, "OnClick", "LeftButton")
    check(not f:IsShown() and ns.Editor.currentTab == "profiles" and P.viewing == P:Main(me), "kudos pop-up: clicking it opens our profile")
    ns.Editor:ShowTab("home")
    kudos(C, me, 2, 1)
    check(not f:IsShown(), "kudos pop-up: the same kudos coming round again doesn't")
    kudos(C, me, 2, 2)
    check(f:IsShown() and G.kudosSeen[C .. ":2:" .. me] == 2, "kudos pop-up: another one from them does")
    f:Hide()
    kudos(C, me, 2, 1, week - 1)
    check(not f:IsShown() and G.kudosSeen[C .. ":2:" .. me] == 1, "kudos pop-up: one taken back is quiet")
    kudos(C, me, 2, 2)
    check(f:IsShown(), "kudos pop-up: and given again shows again")
    f:Hide()
    kudos(A, me, 1, 3, week - 2)
    check(not f:IsShown() and G.kudosSeen[A .. ":1:" .. me] == 3, "kudos pop-up: not for kudos from weeks ago (a new install catching up)")
    kudos(A, B, 3, 1)
    check(not f:IsShown() and G.kudosSeen[A .. ":3:" .. B] == nil, "kudos pop-up: not for someone else's kudos")
    kudos(A, me, 8, 1)
    check(not f:IsShown(), "kudos pop-up: not for a retired kind")
    -- one that arrives in a page of records (the catch-up after logging in) counts too
    kudos(B, me, 5, 1, week, "Helped me with my key", true)
    check(f:IsShown() and f.text:GetText():find("Helpful", 1, true), "kudos pop-up: also when it arrives with a batch of records")
    f:Hide()
    -- for our alt; never from our own characters
    local a = P:Mine()
    a.chars[guild] = a.chars[guild] or {}
    local hadAlt = a.chars[guild]["Jakealt-Realm"]
    a.chars[guild]["Jakealt-Realm"] = now
    kudos(A, "Jakealt-Realm", 4, 1)
    check(f:IsShown() and f.text:GetText():find("Carried me", 1, true), "kudos pop-up: for our alt as well")
    f:Hide()
    kudos("Jakealt-Realm", me, 4, 1)
    check(not f:IsShown(), "kudos pop-up: not from our own alt")
    a.chars[guild]["Jakealt-Realm"] = hadAlt
    -- turned off in Settings: quiet, and not saved up for later
    ns.Editor:ShowTab("settings")
    STUB.Script(checks[7], "OnClick")
    check(ns.db.settings.kudosToasts == false, "settings: Kudos pop-ups off")
    kudos(B, me, 9, 1)
    check(not f:IsShown() and #T.notes == 0 and G.kudosSeen[B .. ":9:" .. me] == 1, "kudos pop-up: off means none")
    STUB.Script(checks[7], "OnClick")
    kudos(B, me, 9, 1)
    check(ns.db.settings.kudosToasts == true and not f:IsShown(), "kudos pop-up: and the ones missed don't pop up when it's back on")
    -- in a fight too
    STUB.combat = true
    kudos(B, me, 7, 1)
    check(f:IsShown() and f.text:GetText():find("Great leader", 1, true) and #T.notes == 0, "kudos pop-up: shows in a fight too")
    STUB.combat = false
    f:Hide()

    -- tidy up
    local store = Sync:Store("kudos")
    for id in pairs(G.kudosSeen) do store[id] = nil end
    store[A .. ":3:" .. B], store[A .. ":8:" .. me], store["Jakealt-Realm:4:" .. me] = nil, nil, nil
    Sync.index = nil
    G.kudosSeen, G.chats = nil, nil
    T.notes = {}
    ns.db.settings.chatWhispers = true
    V.seen, V.dev, ns.db.versions = savedSeen, {}, savedVersions
    for _, e in ipairs(savedGuild) do e[1].online = e[2] end
    for i = #STUB.guild, #savedGuild + 1, -1 do table.remove(STUB.guild, i) end
    Roster:ScanGuild()
    ns.Attendance.keyCache = nil
    ns.Editor:ShowTab("home")
end

-- 0.16.7: guildmates' whispers in the chat window ------------------------------------------------
do
    local Chat, Sync, Roster, T, Home, UI = ns.Chat, ns.Sync, ns.Roster, ns.GroupToast, ns.Home, ns.UI
    local G = ns.db.guild
    local me = Sync:Me()
    -- A has chat, B has it too, C is on an old version, D is offline, E has never had the addon
    local A, B, C, D, E = "Raider03-Realm", "Raider04-Realm", "Raider05-Realm", "Raider06-Realm", "Noaddon-Realm"
    local savedGuild = {}
    for i, m in ipairs(STUB.guild) do savedGuild[i] = { m, m.online } end
    local function member(name, online)
        for _, m in ipairs(STUB.guild) do
            if m.name == name then m.online = online return end
        end
        table.insert(STUB.guild, { name = name, rankIndex = 2, level = 60, online = online, class = "MAGE" })
    end
    member(A, true) member(B, true) member(C, true) member(D, false) member(E, true)
    Roster:ScanGuild()
    local V = ns.Version
    local savedSeen, savedVersions = V.seen, ns.db.versions
    V.seen, V.dev, ns.db.versions = { [A] = "0.16.7", [B] = "0.16.5", [C] = "0.16.4" }, {}, {}
    G.chats = nil
    wipe(Chat.off) wipe(Chat.picked) wipe(Chat.pending)
    Chat.current = nil
    T.notes = {}
    if T.frame then T.frame:Hide() end
    if Chat.frame then Chat.frame:Hide() end
    ns.Editor:ShowTab("home")
    local function count(t) local n = 0 for _ in pairs(t or {}) do n = n + 1 end return n end
    local function last(c) return c.log[#c.log] end
    local function whisperIn(text, from) STUB.Fire("CHAT_MSG_WHISPER", text, from) end
    local function whisperOut(text, to) STUB.Fire("CHAT_MSG_WHISPER_INFORM", text, to) end

    -- who can be chatted with now: the whole guild that's online
    check(Chat:HasChat(A) and Chat:HasChat(B) and not Chat:HasChat(C) and not Chat:HasChat(E) and not Chat:HasChat(me),
        "whispers: the addon's own lines still only reach who has chat")
    check(Chat:CanChat(A) and Chat:CanChat(C) and Chat:CanChat(E) and not Chat:CanChat(D) and not Chat:CanChat(me)
        and not Chat:CanChat("Stranger-Realm"), "whispers: but any guildmate who's online can be chatted with")
    local buddies = Chat:Buddies()
    local pos, ordered, seenPlain = {}, true, false
    for i, n in ipairs(buddies) do
        pos[n] = i
        if Chat:HasChat(n) then ordered = ordered and not seenPlain else seenPlain = true end
    end
    check(pos[A] == 1 and pos[B] == 2 and pos[C] and pos[E] and not pos[D] and not pos[me] and ordered,
        "whispers: the list has everyone online, those with chat first")

    -- a guildmate's whisper lands in the chat with them: unread, no pop-up or sound of ours (the game has shown it)
    STUB.sounds, STUB.sent, STUB.said = {}, {}, {}
    local link = "want this? |cff0070dd|Hitem:2100::::::::60|h[Precisely Calibrated Boomstick]|h|r"
    whisperIn(link, E)
    local ec = Chat:Get({ me, E })
    check(ec and #ec.log == 1 and last(ec).from == E and last(ec).w == true and last(ec).text == link and ec.unread == 1 and count(G.chats) == 1,
        "whispers: one from a guildmate is kept in the chat with them, unread")
    check(not (T.frame and T.frame:IsShown()) and #T.notes == 0 and #STUB.sounds == 0 and #STUB.sent == 0,
        "whispers: no pop-up or sound of ours for it, and nothing sent")
    Home:Refresh()
    check(Home.chatsCard.rows[1].item == ec and Home.chatsCard.rows[1].right:GetText() == "1"
        and Home.chatsCard.rows[1].text:GetText():find("|Hitem:2100", 1, true), "whispers: Home's Chats card counts it (the link as the game sent it)")
    -- one we sent from the game's own chat box is kept too, and answering means we've read theirs
    whisperOut("yes please", "Noaddon-Realm")
    check(#ec.log == 2 and last(ec).from == me and last(ec).w == true and last(ec).text == "yes please" and ec.unread == 0
        and Home.chatsCard.rows[1].right:GetText() == "now" and Home.chatsCard.rows[1].text:GetText():find("You: yes please", 1, true),
        "whispers: our own whisper to them too, which marks theirs read")
    whisperIn("short name works", "Noaddon")
    check(#ec.log == 3 and last(ec).from == E, "whispers: (however the game spells their name)")
    -- what isn't kept
    local function ignored(fn)
        local chats, lines = count(G.chats), #ec.log
        fn()
        return count(G.chats) == chats and #ec.log == lines
    end
    check(ignored(function() whisperIn("psst", "Stranger-Realm") end) and ignored(function() whisperOut("hi", "Stranger-Realm") end),
        "whispers: not with people outside the guild")
    check(ignored(function() whisperIn({ __secret = true }, E) end) and ignored(function() whisperIn("hi", { __secret = true }) end)
        and ignored(function() whisperIn(nil, E) end) and ignored(function() whisperIn("", E) end),
        "whispers: not ones the game hides from addons, or empty ones")
    check(ignored(function() whisperIn("me?", "Jake-Realm") end), "whispers: not our own name")
    ns.db.settings.chatWhispers = false
    check(ignored(function() whisperIn("off", E) end) and not Chat:CanChat(E) and Chat:CanChat(A), "whispers: none when Guild whispers is off")
    ns.db.settings.chatWhispers = true
    ns.db.settings.chat = false
    check(ignored(function() whisperIn("chat off", E) end), "whispers: none when group chat is off")
    ns.db.settings.chat = true

    -- shown as the game sent it (its links work); an addon line is still escaped
    Chat:Open(ec)
    local msgs = Chat.log.__messages
    check(msgs[1]:find("|Hitem:2100", 1, true) and not msgs[1]:find("||Hitem", 1, true) and msgs[1]:find("Noaddon", 1, true),
        "whispers: shown as the game sent it, item link and all")
    local got
    local realItemRef = SetItemRef
    SetItemRef = function(l, t, b) got = l .. "/" .. b end
    STUB.Script(Chat.log, "OnHyperlinkClick", "item:2100::::::::60", "[Precisely Calibrated Boomstick]", "LeftButton")
    check(got == "item:2100::::::::60/LeftButton", "whispers: clicking a link opens it like the game's chat does")
    SetItemRef = realItemRef
    -- reading the open chat: a new whisper just appears
    whisperIn("you there", E)
    check(ec.unread == 0 and Chat.log.__messages[#Chat.log.__messages]:find("you there", 1, true), "whispers: in the open chat it just appears")

    -- the heading says how a line gets there
    check(Chat.pane.how:GetText() == "Sent as whispers", "whispers: the chat with someone without the addon says lines go as whispers")
    -- typing to them sends an ordinary whisper; the line is the game's echo of it, once
    STUB.said, STUB.sent, STUB.timers = {}, {}, {}
    local lines = #ec.log
    check(Chat:Send(ec, "be there | soon") == true and #STUB.said == 1 and STUB.said[1].type == "WHISPER" and STUB.said[1].target == "Noaddon"
        and STUB.said[1].text == "be there || soon" and #STUB.sent == 0, "whispers: a line to them goes as a whisper (a | made safe), not an addon message")
    check(#ec.log == lines + 1 and last(ec).from == me and last(ec).w and Chat.pending[E] == nil, "whispers: and shows once, when the game says it went")
    STUB.Advance(Chat.WHISPER_WAIT + 1)
    check(#ec.log == lines + 1, "whispers: (no complaint afterwards)")
    -- one the game swallows is noticed
    STUB.whisperLost = true
    lines = #ec.log
    check(Chat:Send(ec, "hello?") == true and #ec.log == lines and Chat.pending[E] ~= nil, "whispers: one that doesn't come back isn't shown as sent")
    STUB.Advance(Chat.WHISPER_WAIT)
    check(#ec.log == lines + 1 and last(ec).sys and last(ec).text == "That didn't reach Noaddon. Whisper them from the game's chat box."
        and Chat.pending[E] == nil, "whispers: and after a moment the chat says it didn't go")
    STUB.whisperLost = nil
    -- the game refusing chat, or no way to send: said at once, the text stays in the box
    STUB.restricted = true
    STUB.said = {}
    lines = #ec.log
    Chat.input:SetText("in a boss fight")
    STUB.Script(Chat.input, "OnEnterPressed")
    check(#STUB.said == 0 and #ec.log == lines + 1 and last(ec).sys and last(ec).text:find("Whispers can't be sent from here right now", 1, true)
        and Chat.input:GetText() == "in a boss fight", "whispers: when the game is refusing chat it says so and keeps what was typed")
    STUB.restricted = false
    local realSend = SendChatMessage
    SendChatMessage = function() error("blocked") end
    lines = #ec.log
    check(Chat:Send(ec, "blocked?") == false and #ec.log == lines + 1 and last(ec).text:find("That didn't reach Noaddon", 1, true)
        and Chat.pending[E] == nil, "whispers: a whisper the game throws out is reported at once")
    -- the newer call is used where the client has it
    local viaNew
    C_ChatInfo.SendChatMessage = function(text, chatType, _, target) viaNew = text .. ">" .. chatType .. ">" .. target end
    Chat:Send(ec, "new api")
    check(viaNew == "new api>WHISPER>Noaddon", "whispers: sent with C_ChatInfo.SendChatMessage where there is one")
    C_ChatInfo.SendChatMessage = nil
    SendChatMessage = realSend
    wipe(Chat.pending)
    STUB.timers = {}

    -- someone with chat still gets the addon's own lines, and nothing is whispered
    STUB.said, STUB.sent, STUB.allowance = {}, {}, 10
    Chat:OpenWith({ A })
    local ac = Chat.current
    Chat:Send(ac, "addon way")
    check(#STUB.said == 0 and #STUB.sent == 1 and STUB.sent[1].channel == "WHISPER" and STUB.sent[1].text:sub(1, 1) == "C"
        and Chat.pane.how:GetText() == "" and last(ac).w == nil, "whispers: someone with chat gets it the addon's way")
    -- unless they've turned chat off: then a whisper it is
    STUB.Fire("CHAT_MSG_ADDON", "PogRaid", "CAAAAN", "WHISPER", A)
    STUB.said, STUB.sent = {}, {}
    Chat:Send(ac, "whisper then")
    check(#STUB.said == 1 and STUB.said[1].target == "Raider03" and #STUB.sent == 0 and Chat:CanChat(A) and not Chat:HasChat(A)
        and last(ac).w, "whispers: someone who turned chat off can still be whispered")
    wipe(Chat.off)
    -- offline: nothing goes anywhere
    STUB.said, STUB.sent = {}, {}
    local dc = Chat:Get({ me, D }, true)
    Chat:Send(dc, "you on?")
    check(#STUB.said == 0 and #STUB.sent == 0 and last(dc).sys and last(dc).text:find("Nobody in this chat is online", 1, true),
        "whispers: nobody offline is whispered")
    Chat:Delete(dc)
    -- an old version of the addon: a whisper too (it has no chat)
    STUB.said, STUB.sent = {}, {}
    Chat:OpenWith({ C })
    Chat:Send(Chat.current, "update your addon")
    check(#STUB.said == 1 and STUB.said[1].target == "Raider05" and #STUB.sent == 0 and Chat.pane.how:GetText() == "Sent as whispers",
        "whispers: someone on an old version is whispered")
    -- the practice chat still sends nothing
    STUB.said, STUB.sent, STUB.timers = {}, {}, {}
    SlashCmdList.POGRAID("chat test")
    local partner = Chat:Others(Chat.current)[1]
    member(partner, true) -- (online and without chat: a real chat with them would go as whispers)
    Roster:ScanGuild()
    V.seen[partner] = nil
    Chat:Refresh()
    Chat:Send(Chat.current, "testing")
    check(Chat.current.test and #STUB.said == 0 and #STUB.sent == 0 and Chat.pane.how:GetText() == "", "whispers: the practice chat whispers nobody")
    Chat:Delete(Chat.current)
    STUB.timers = {}

    -- the picker: everyone online, the whisper-only marked; they can't be put in a group
    Chat:Open(ec)
    local pk = Chat.picker
    STUB.Script(Chat.newBtn, "OnClick")
    local function rowFor(name)
        for off = 0, 80 do
            pk.offset = off
            Chat:RefreshPicker()
            for _, row in ipairs(pk.rows) do
                if row:IsShown() and row.item == name then return row end
            end
            if pk.offset ~= off then break end
        end
    end
    check(rowFor(A).right:GetText() == "" and rowFor(E).right:GetText() == "whisper" and rowFor(C).right:GetText() == "whisper"
        and not rowFor(D) and not rowFor(me), "whispers: someone without chat is marked in the picker")
    check(#Chat:PickList() > Chat.layout.PICK_ROWS and pk.scroll.tex:IsShown(), "whispers: (a guild's worth of names scrolls)")
    local addonHint = "A group chat needs the addon on everyone."
    STUB.printed = {}
    STUB.Script(rowFor(A), "OnClick")
    local eRow = rowFor(E)
    check(eRow.dim and not eRow:IsEnabled() and eRow:GetAlpha() < 0.5 and pk.hint:GetText() == addonHint,
        "whispers: with someone picked, people without chat are greyed out and the picker says why")
    check(not rowFor(B).dim and rowFor(B):IsEnabled() and rowFor(B):GetAlpha() == 1 and not rowFor(A).dim, "whispers: (people with chat aren't)")
    STUB.Script(rowFor(E), "OnClick")
    check(Chat.picked[A] and not Chat.picked[E] and count(Chat.picked) == 1 and #STUB.printed == 0,
        "whispers: a greyed-out name can't be picked, and nothing is printed to chat about it")
    STUB.Script(rowFor(B), "OnClick")
    check(Chat.picked[A] and Chat.picked[B] and pk.start.label:GetText() == "Start chat (2)", "whispers: (people with chat still group up)")
    STUB.Script(rowFor(A), "OnClick")
    STUB.Script(rowFor(B), "OnClick")
    check(count(Chat.picked) == 0 and not rowFor(E).dim and not rowFor(C).dim and pk.hint:GetText() == "Pick one person, or several for a group.",
        "whispers: with nobody picked, anyone can be")
    STUB.Script(rowFor(E), "OnClick")
    check(Chat.picked[E] and rowFor(E).sel:IsShown() and not rowFor(E).dim and rowFor(A).dim and rowFor(C).dim and pk.hint:GetText() == addonHint
        and pk.start:IsEnabled() and pk.start.label:GetText() == "Start chat", "whispers: someone without chat is picked alone")
    STUB.Script(rowFor(A), "OnClick")
    check(not Chat.picked[A] and count(Chat.picked) == 1, "whispers: nobody can be added to them")
    STUB.Script(pk.start, "OnClick")
    check(Chat.current == ec and count(Chat.picked) == 0 and not Chat.picking, "whispers: Start chat opens the chat with them")
    -- the search finds people by any part of their name
    STUB.Script(Chat.newBtn, "OnClick")
    pk.search:SetText("noadd")
    check(pk.rows[1].item == E and not pk.rows[2]:IsShown(), "whispers: the search finds someone without the addon")
    STUB.Script(pk.search, "OnEnterPressed")
    check(Chat.current == ec and not Chat.picking, "whispers: and Enter opens the chat with them")
    -- a chat holds eight: with seven picked nobody else can be
    local extra = {}
    for i = 1, 8 do
        extra[i] = ("Extra%02d-Realm"):format(i)
        member(extra[i], true)
        V.seen[extra[i]] = "0.16.7"
    end
    Roster:ScanGuild()
    STUB.Script(Chat.newBtn, "OnClick")
    for i = 1, 7 do STUB.Script(rowFor(extra[i]), "OnClick") end
    check(count(Chat.picked) == 7 and rowFor(extra[8]).dim and rowFor(A).dim and not rowFor(extra[1]).dim
        and pk.hint:GetText() == "A chat holds 8 people at most." and pk.start.label:GetText() == "Start chat (7)", "picker: a chat holds eight, us included")
    STUB.Script(rowFor(extra[8]), "OnClick")
    check(count(Chat.picked) == 7, "picker: (the eighth can't be picked)")
    -- someone picked who logs off drops out
    member(extra[1], false)
    Roster:ScanGuild()
    STUB.Fire("GUILD_ROSTER_UPDATE")
    check(count(Chat.picked) == 6 and not Chat.picked[extra[1]] and not rowFor(extra[1]) and not rowFor(extra[8]).dim
        and pk.start.label:GetText() == "Start chat (6)", "picker: someone picked who logs off drops out")
    pk.offset = 0
    STUB.Script(pk.cancel, "OnClick")
    check(Chat.current == ec and not Chat.picking, "picker: (and Cancel)")

    -- someone coming or going redraws the list and the heading, not the log (it would lose its place)
    local kept = Chat.log.__messages
    V.seen[E] = "0.16.7"
    STUB.Fire("GUILD_ROSTER_UPDATE")
    check(Chat.log.__messages == kept and Chat.pane.how:GetText() == "", "whispers: a roster change updates the heading and leaves the log alone")
    V.seen[E] = nil
    STUB.Fire("GUILD_ROSTER_UPDATE")
    check(Chat.pane.how:GetText() == "Sent as whispers", "whispers: (and back)")

    -- the Guild whispers check in the title bar
    local chk = Chat.whisperCheck
    local fl, ft, fw, fh = STUB.rect(Chat.frame)
    local kl, kt, kw, kh = STUB.rect(chk)
    check(chk.checked and chk.label:GetText() == "Guild whispers" and near(kt - kh / 2, ft - 15) and kl + kw <= fl + fw - 10 - 21 - 6 + 0.5
        and kl > fl + 60, "chat window: a Guild whispers check in the title bar, clear of the title and the X")
    STUB.Script(chk, "OnClick")
    check(ns.db.settings.chatWhispers == false and not chk.checked and not Chat:CanChat(E) and Chat.pane.how:GetText() == "",
        "chat window: unticking it turns whispers off")
    STUB.Script(Chat.newBtn, "OnClick")
    check(rowFor(A) and not rowFor(E) and not rowFor(C), "chat window: and the picker goes back to who has chat")
    STUB.Script(chk, "OnClick")
    check(ns.db.settings.chatWhispers == true and chk.checked and Chat:CanChat(E) and rowFor(E), "chat window: and on again, with everyone back")
    pk.offset = 0
    STUB.Script(pk.cancel, "OnClick")

    -- Sound and Pop-ups (0.16.8, Jake: "mute sounds ... a disable popups button"): the window's own switches for a new line
    local snd, pop = Chat.soundCheck, Chat.toastCheck
    local sl, st, sw, sh = STUB.rect(snd)
    local ol, ot, ow, oh = STUB.rect(pop)
    kl, kt, kw, kh = STUB.rect(chk)
    check(snd.checked and pop.checked and snd.label:GetText() == "Sound" and pop.label:GetText() == "Pop-ups"
        and ns.db.settings.chatSound == true and ns.db.settings.chatToasts == true, "chat window: Sound and Pop-ups switches, on by default")
    check(near(ol - (sl + sw), 16) and near(kl - (ol + ow), 16) and near(st, ot) and near(ot, kt) and sh == kh and sl > fl + 60
        and sw == 22 + snd.label:GetStringWidth() and ow == 22 + pop.label:GetStringWidth() and kw == 22 + chk.label:GetStringWidth()
        and near(kl + kw, fl + fw - 37), "chat window: the three switches in a row before the X, each as wide as its words, 16px apart")
    STUB.Script(snd, "OnEnter")
    check(GameTooltip.shown and GameTooltip.lines[1] == "Sound", "chat window: each switch says what it does when hovered")
    STUB.Script(snd, "OnLeave")
    check(not GameTooltip.shown, "chat window: (and the tooltip goes)")
    Chat.frame:Hide()
    T.notes = {}
    T.frame:Hide()
    local function lineFrom(text)
        STUB.sounds = {}
        STUB.Fire("CHAT_MSG_ADDON", "PogRaid", "CAAAAM" .. Sync.Enc(#me, 2) .. me .. text, "WHISPER", A)
    end
    local wa = Chat:Get({ me, A }, true)
    lineFrom("both on")
    check(T.frame:IsShown() and STUB.sounds[1] == SOUNDKIT.TELL_MESSAGE and wa.log[#wa.log].text == "both on", "chat window: (a new line pops up and sounds)")
    T.frame:Hide()
    STUB.Script(snd, "OnClick")
    lineFrom("muted")
    check(ns.db.settings.chatSound == false and not snd.checked and T.frame:IsShown() and T.frame.text:GetText():find("muted", 1, true)
        and #STUB.sounds == 0, "chat window: Sound off: the pop-up without the sound")
    T.frame:Hide()
    STUB.Script(snd, "OnClick")
    STUB.Script(pop, "OnClick")
    local unread = wa.unread
    lineFrom("no pop-up")
    check(ns.db.settings.chatToasts == false and not pop.checked and snd.checked and not T.frame:IsShown() and #T.notes == 0
        and STUB.sounds[1] == SOUNDKIT.TELL_MESSAGE and wa.unread == unread + 1, "chat window: Pop-ups off: the sound and the unread count, no pop-up")
    STUB.Script(snd, "OnClick")
    lineFrom("silent")
    check(not T.frame:IsShown() and #T.notes == 0 and #STUB.sounds == 0 and wa.unread == unread + 2 and wa.log[#wa.log].text == "silent",
        "chat window: both off: the line just waits, unread")
    -- other pop-ups are their own business
    T:Note({ text = "something else" })
    check(T.frame:IsShown() and T.frame.text:GetText() == "something else", "chat window: (other pop-ups aren't touched)")
    T.frame:Hide()
    STUB.Script(snd, "OnClick")
    STUB.Script(pop, "OnClick")
    check(ns.db.settings.chatSound == true and ns.db.settings.chatToasts == true and snd.checked and pop.checked, "chat window: and both on again")

    -- In game chat (0.16.8, Jake): off unless ticked; a new line is then also written to the game's chat box
    do
        local echo = Chat.echoCheck
        local el, et, ew = STUB.rect(echo)
        local sl2 = STUB.rect(snd)
        check(ns.db.settings.chatEcho == false and not echo.checked and echo.label:GetText() == "In game chat"
            and near(sl2 - (el + ew), 16) and near(et, st) and el > fl + 60, "chat window: an In game chat switch, off, 16px before Sound")
        STUB.printed = {}
        lineFrom("quiet")
        check(#STUB.printed == 0, "in game chat: nothing is written there by default")
        STUB.Script(echo, "OnClick")
        lineFrom("loud | one")
        -- (the [label] is a link: the words without it)
        local function plain(s) return (s:gsub("|Haddon:[^|]*|h", ""):gsub("|h", "")) end
        check(ns.db.settings.chatEcho == true and echo.checked and #STUB.printed == 1 and plain(STUB.printed[1]) == "[Pog chat] Raider03: loud || one",
            "in game chat: ticked, a new line is written to the chat box too (escaped)")
        -- clicking its [Pog chat] opens that chat, ready to answer (0.16.9, Jake)
        local link = STUB.printed[1]:match("^|H(addon:PogRaid:chat:%d+)|h%[Pog chat%]|h Raider03: ")
        check(link ~= nil and Chat:Link(wa, "x") == "|H" .. link .. "|h[x]|h", "in game chat: the [label] is a link to that chat, the same one each time")
        Chat.frame:Hide()
        Chat.current = nil
        wa.unread = 2
        SetItemRef(link, "[Pog chat]", "LeftButton")
        check(STUB.itemRef == link and Chat.frame:IsShown() and Chat.current == wa and wa.unread == 0 and Chat.input.__focus and not Chat.picking,
            "in game chat: clicking the link opens the chat, read, ready to type")
        STUB.Script(Chat.newBtn, "OnClick")
        SetItemRef(link, "[Pog chat]", "LeftButton")
        check(not Chat.picking and Chat.current == wa and Chat.log:IsShown(), "in game chat: (also from behind the New chat picker)")
        Chat.frame:Hide()
        Chat.current = nil
        SetItemRef("item:2100::::::::60", "[Boomstick]", "LeftButton")
        SetItemRef("addon:questie:offer:1", "[More Info]", "LeftButton")
        SetItemRef("addon:PogRaid:chat:999", "[x]", "LeftButton")
        SetItemRef("addon:PogRaid:chat:1x", "[x]", "LeftButton")
        check(not Chat.frame:IsShown() and Chat:OnLink("item:1") == false and Chat:OnLink(nil) == false and Chat:OnLink("addon:PogRaid:chat:999") == true,
            "in game chat: other links, and ours for a chat that isn't there, open nothing")
        ns.db.settings.chat = false
        SetItemRef(link, "[Pog chat]", "LeftButton")
        check(not Chat.frame:IsShown(), "in game chat: nor with chat turned off")
        ns.db.settings.chat = true
        local gone = Chat:Get({ me, E }, true)
        local goneLink = Chat:Link(gone, "x"):match("|H([^|]+)|h")
        Chat:Delete(gone)
        SetItemRef(goneLink, "[x]", "LeftButton")
        check(not Chat.frame:IsShown() and goneLink ~= link, "in game chat: a deleted chat's link opens nothing")
        wa.unread = 0
        whisperIn("a real whisper", E)
        Chat:Send(wa, "my own line")
        check(#STUB.printed == 1, "in game chat: not whispers (the game prints those), nor our own lines")
        Chat:Open(wa)
        lineFrom("while open")
        check(#STUB.printed == 2, "in game chat: also while that chat is open")
        Chat.frame:Hide()
        T.notes = {}
        T.frame:Hide()
    end

    -- a group chat's own name and picture, shared with the group (0.16.8, Jake: "like imessage")
    do
        local function wireTo(op, from, others, rest)
            local list = table.concat(others, ",")
            STUB.Fire("CHAT_MSG_ADDON", "PogRaid", "CAAAA" .. op .. Sync.Enc(#list, 2) .. list .. rest, "WHISPER", from)
        end
        local function meta(from, others, at, icon, name) wireTo("R", from, others, at .. "~" .. icon .. "~" .. name) end
        local function sys(c) local l = c.log[#c.log] return l.sys and l.text end
        wipe(Chat.told)
        STUB.printed = {}
        STUB.now = STUB.now + 2 -- (so this chat is the newest, whatever else was said this second)
        wireTo("M", A, { me, B }, "hi all")
        local gc = Chat:Get({ me, A, B })
        check(gc and Chat:IsGroup(gc) and not Chat:IsGroup(wa) and Chat:Picture(gc) == Chat.GROUP_ICON and Chat:Picture(wa) == ns.Profiles:Portrait(A)
            and Chat:Title(gc, true) == "Raider03, Raider04" and gc.name == nil, "group: a chat of three or more is a group, with a picture of its own")
        check(STUB.printed[1]:gsub("|Haddon:[^|]*|h", ""):gsub("|h", "") == "[Raider03, Raider04] Raider03: hi all"
            and STUB.printed[1]:find("|Haddon:PogRaid:chat:%d+|h%[Raider03, Raider04%]|h"), "in game chat: a group's line says which group, as a link to it")
        T.notes = {}
        T.frame:Hide()
        -- its heading: the picture, who's in it, and Edit; a one-to-one chat has the person's portrait and no Edit
        Chat:Open(gc)
        local pane = Chat.pane
        local pl, pt, pw = STUB.rect(pane)
        local il, it, iw, ih = STUB.rect(pane.pic)
        local wl = STUB.rect(pane.with)
        local dl, dt, dw, dh = STUB.rect(pane.edit)
        check(pane.pic:IsShown() and pane.pic:GetTexture() == Chat.GROUP_ICON and pane.edit:IsShown() and pane.edit.label:GetText() == "Edit"
            and near(il - pl, 10) and iw == 16 and ih == 16 and near(wl - (il + iw), 6) and near(it - ih / 2, dt - dh / 2)
            and (pl + pw) - (dl + dw) <= 12 and wl + pane.with:GetWidth() <= dl, "group: its heading has the picture, the people and Edit")
        local row = Chat.left.rows[1]
        local rl = STUB.rect(row)
        local ril, _, riw = STUB.rect(row.pic)
        local rtl = STUB.rect(row.text)
        check(row.item.chat == gc and row.pic:IsShown() and row.pic:GetTexture() == Chat.GROUP_ICON and near(ril - rl, 6) and riw == 16
            and near(rtl - (ril + riw), 6), "group: its row in the list has the picture before the name")
        Chat:Open(wa)
        check(pane.pic:GetTexture() == ns.Profiles:Portrait(A) and not pane.edit:IsShown(), "group: a one-to-one chat shows the person, and has no Edit")
        local menu
        local realMenu, realPrompt, realPicker = UI.ShowMenu, UI.Prompt, UI.Picker
        UI.ShowMenu = function(_, e) menu = e end
        local function entry(text)
            for _, e in ipairs(menu or {}) do if e.text == text then return e end end
        end
        Chat:Menu(row, wa)
        check(#menu == 2 and menu[1].header and menu[2].text == "Delete chat", "group: a one-to-one chat's menu is just Delete")
        check(Chat:SetMeta(wa, "nope", 1) == false and wa.name == nil and wa.icon == nil, "group: a one-to-one chat can't be named")
        Chat:Open(gc)
        STUB.Script(pane.edit, "OnClick")
        check(menu[1].text == "Raider03, Raider04" and entry("Name this chat") and entry("Choose a picture") and menu[#menu].text == "Delete chat",
            "group: Edit offers a name and a picture")
        -- naming it
        local asked
        UI.Prompt = function(_, _, _, label, initial, onAccept) asked = { label = label, initial = initial, accept = onAccept } end
        entry("Name this chat").func()
        STUB.sent, STUB.allowance = {}, 10
        STUB.printed = {}
        asked.accept("  Raid | planning crew for tonight ")
        local list = A .. "," .. B
        check(asked.initial == "" and gc.name == "Raid / planning crew for" and #gc.name == Chat.MAX_NAME and gc.metaAt ~= nil
            and sys(gc) == 'You named the chat "Raid / planning crew for".', "group: naming it (tidied and cut to length)")
        check(#STUB.sent == 2 and STUB.sent[1].target == "Raider03" and STUB.sent[2].target == "Raider04" and STUB.sent[1].channel == "WHISPER"
            and STUB.sent[1].text:sub(6) == "R" .. Sync.Enc(#list, 2) .. list .. gc.metaAt .. "~~Raid / planning crew for",
            "group: the name is whispered to everyone in the chat")
        check(Chat:Title(gc) == gc.name and pane.with:GetText() == gc.name and Chat.left.rows[1].text:GetText() == gc.name
            and Chat:Members(gc, true) == "Raider03, Raider04", "group: it goes by its name in the heading and the list")
        ns.Editor:ShowTab("home")
        Home:RefreshChats()
        check(Home.chatsCard.rows[1].item == gc and Home.chatsCard.rows[1].text:GetText():find("Raid / planning crew for", 1, true)
            and Home.chatsCard.rows[1].text:GetText():find("Raider03: hi all", 1, true) and Home.chatsCard.rows[1].pic:GetTexture() == Chat.GROUP_ICON,
            "group: and on Home's Chats card, with who said the last line")
        local stamp = gc.metaAt
        STUB.sent = {}
        asked.accept("Raid / planning crew for")
        check(#STUB.sent == 0 and gc.metaAt == stamp, "group: the same name again changes nothing")
        STUB.Script(pane.edit, "OnClick")
        check(entry("Rename this chat") ~= nil and entry("Name this chat") == nil, "group: (then it's Rename)")
        entry("Rename this chat").func()
        check(asked.initial == "Raid / planning crew for", "group: renaming starts from its name")
        -- a picture, from the same icons as a profile's portrait
        local offered
        UI.Picker = function(anchor, items, cols, size, onPick, rows, selected) offered = { anchor = anchor, items = items, onPick = onPick, selected = selected } end
        entry("Choose a picture").func()
        STUB.sent = {}
        offered.onPick(3)
        local icon = offered.items[3]
        check(offered.anchor == pane.pic and #offered.items >= 9 and type(icon) == "number" and gc.icon == icon and gc.metaAt > stamp
            and Chat:Picture(gc) == icon and pane.pic:GetTexture() == icon and Chat.left.rows[1].pic:GetTexture() == icon
            and sys(gc) == "You changed the chat's picture.", "group: choosing a picture")
        check(#STUB.sent == 2 and STUB.sent[2].text:sub(6) == "R" .. Sync.Enc(#list, 2) .. list .. gc.metaAt .. "~" .. icon .. "~Raid / planning crew for",
            "group: the picture is shared too")
        entry("Choose a picture").func()
        check(offered.selected == 3, "group: the picker opens on the picture it has")
        -- someone else's change: the newest wins
        STUB.sent = {}
        local at = gc.metaAt + 5
        meta(A, { me, B }, at, "135846", "Frost | squad")
        check(gc.name == "Frost / squad" and gc.icon == 135846 and gc.metaAt == at and sys(gc) == 'Raider03 named the chat "Frost / squad".'
            and #STUB.sent == 0 and pane.with:GetText() == "Frost / squad", "group: someone else's newer name and picture are taken")
        meta(B, { me, A }, at - 3, "", "Old name")
        check(gc.name == "Frost / squad" and gc.metaAt == at and #STUB.sent == 1 and STUB.sent[1].target == "Raider04"
            and STUB.sent[1].text:sub(6) == "R" .. Sync.Enc(#list, 2) .. list .. at .. "~135846~Frost / squad",
            "group: an older one is turned down, and its sender told the newer")
        meta(B, { me, A }, at - 3, "", "Old name")
        check(#STUB.sent == 1, "group: (told once)")
        meta(A, { me, B }, at, "1", "Same stamp")
        check(gc.name == "Frost / squad" and #STUB.sent == 1, "group: one with the stamp we have changes nothing")
        local lines = #gc.log
        meta(A, { me, B }, at + 1, "135846", "")
        check(gc.name == nil and gc.icon == 135846 and sys(gc) == "Raider03 removed the chat's name." and Chat:Title(gc, true) == "Raider03, Raider04",
            "group: a name can be removed")
        meta(A, { me, B }, at + 2, "135812", "")
        check(gc.icon == 135812 and sys(gc) == "Raider03 changed the chat's picture.", "group: a picture alone can change")
        -- what's turned away
        lines = #gc.log
        local chats = count(G.chats)
        meta(A, { me, B }, ns.Now() + 99999, "1", "From the future")
        meta(A, { me, B }, at + 3, "123456789", "Icon too long")
        wireTo("R", A, { me, B }, "junk")
        wireTo("R", A, { me, B }, "")
        meta(A, { B, D }, at + 3, "1", "Not our chat")
        meta("Stranger-Realm", { me, B }, at + 3, "1", "Not a guildie")
        meta(A, { me }, at + 3, "1", "Just us two")
        check(#gc.log == lines and gc.name == nil and gc.icon == 135812 and wa.name == nil and count(G.chats) == chats,
            "group: junk, a far-off date, a chat we aren't in, an outsider's or a one-to-one's are ignored")
        ns.db.settings.chat = false
        STUB.sent = {}
        meta(A, { me, B }, at + 4, "1", "While off")
        check(gc.name == nil and #STUB.sent == 0, "group: nothing is taken (or answered) with chat off")
        ns.db.settings.chat = true
        -- someone who writes without having heard it is told, once
        Chat:SetMeta(gc, "Crew", gc.icon)
        wipe(Chat.told)
        STUB.sent = {}
        wireTo("M", B, { me, A }, "what did I miss")
        check(#STUB.sent == 1 and STUB.sent[1].target == "Raider04" and STUB.sent[1].text:sub(6):find("~135812~Crew", 1, true), "group: someone who writes without having heard the name is told it")
        wireTo("M", B, { me, A }, "thanks")
        check(#STUB.sent == 1, "group: once")
        -- its pop-up and its line in the game's chat box say the name
        Chat.frame:Hide()
        T.notes = {}
        T.frame:Hide()
        STUB.printed = {}
        wireTo("M", A, { me, B }, "pull")
        check(T.frame:IsShown() and T.frame.sub:GetText() == "Crew" and STUB.printed[1]:find("|h%[Crew%]|h Raider03: pull$") ~= nil
            and STUB.printed[1]:match("|H(addon:PogRaid:chat:%d+)|h") == Chat:Link(gc, "x"):match("|H([^|]+)|h"),
            "group: its pop-up and its game chat line go by the name (the link is still the same chat's)")
        T.notes = {}
        T.frame:Hide()
        -- only people with chat are sent it
        STUB.sent = {}
        V.seen[B] = "0.16.4"
        Chat:SetMeta(gc, "Crew two", gc.icon)
        check(#STUB.sent == 1 and STUB.sent[1].target == "Raider03", "group: only people the addon reaches are sent it")
        V.seen[B] = "0.16.5"
        UI.ShowMenu, UI.Prompt, UI.Picker = realMenu, realPrompt, realPicker
        STUB.Script(Chat.echoCheck, "OnClick")
        check(ns.db.settings.chatEcho == false, "in game chat: (and off again)")
        wipe(Chat.told)
    end

    -- tidy up
    G.chats = nil
    Chat.current = nil
    Chat.frame:Hide()
    wipe(Chat.off) wipe(Chat.picked) wipe(Chat.pending)
    STUB.said, STUB.sent, STUB.timers = {}, {}, {}
    V.seen, V.dev, ns.db.versions = savedSeen, {}, savedVersions
    for _, e in ipairs(savedGuild) do e[1].online = e[2] end
    for i = #STUB.guild, #savedGuild + 1, -1 do table.remove(STUB.guild, i) end
    Roster:ScanGuild()
    ns.Attendance.keyCache = nil
    ns.Editor:ShowTab("home")
end

-- 0.16.9: Motherlode, the peg-drop roguelike (Lode.lua) --------------------------------------------
do
    local Lode, Sync = ns.Lode, ns.Sync
    -- (0.19.0: these watch one peg or one bomb at a time, so no cart to catch it and no cave-ins;
    --  the block after this one is about those)
    local realCartW, realCaveIn = Lode.CART_W, Lode.CAVE_IN
    Lode.CART_W, Lode.CAVE_IN = -1, false
    -- (0.20.0: every upgrade is a class's spell. These runs have no class, so they draw on one of
    --  each upgrade there is, under whichever class's name comes first.)
    Lode.SPELLS.none = {}
    do
        local got = {}
        for _, class in ipairs({ "warrior", "mage", "rogue", "hunter" }) do
            for _, u in ipairs(Lode.SPELLS[class]) do
                if not got[u[1]] then
                    got[u[1]] = true
                    Lode.SPELLS.none[#Lode.SPELLS.none + 1] = u
                end
            end
        end
    end
    -- Start run now asks for a class first: these runs have none
    local function startRun(o)
        STUB.Script(o.start, "OnClick")
        if Lode.picking then Lode:NewRun(nil, false) end
    end
    local Run = Lode.Run
    local W, H, STEP = Lode.W, Lode.H, Lode.STEP
    local function count(t) local n = 0 for _ in pairs(t or {}) do n = n + 1 end return n end
    local function peg(x, y, kind) return { x = x, y = y, kind = kind or "ore", hits = 0 } end
    -- play the bombs in the air out; how long it took, and whether they stayed inside the walls
    local function fly(run, limit)
        local t, inside, most = 0, true, 0
        while run.state == "flying" and t < (limit or 60) do
            run:Step(0.02)
            t = t + 0.02
            most = math.max(most, #run.balls)
            for _, b in ipairs(run.balls) do
                if b.x < 0 or b.x > W or b.y < 0 then inside = false end
            end
        end
        return t, inside, most
    end

    -- the dice: a seed gives the same run every time
    do
        local a, b, c = Lode.Rng(42), Lode.Rng(42), Lode.Rng(43)
        local same, differs, inRange = true, false, true
        for _ = 1, 200 do
            local x, y, z = a(), b(), c()
            if x ~= y then same = false end
            if x ~= z then differs = true end
            if x < 0 or x >= 1 then inRange = false end
        end
        check(same and differs and inRange, "lode: the same seed rolls the same dice, between 0 and 1")
        check(Lode.Rng(0)() ~= nil and Lode.Rng(-5)() < 1 and Lode.Rng("x")() < 1, "lode: any seed will do")
        -- where it has got to is in its box, and another carries on from there (saved runs)
        local box = {}
        local g1 = Lode.Rng(42, box)
        g1() g1() g1()
        local g2 = Lode.Rng(nil, { s = box.s })
        local same = type(box.s) == "number"
        for _ = 1, 20 do if g1() ~= g2() then same = false end end
        check(same, "saved runs: a generator carries on from where another had got to")
        check(Lode.Rng(42, { s = 999 })() == Lode.Rng(42)() and Lode.Rng(nil, { s = "x" })() == Lode.Rng(1)(), "saved runs: (a seed starts it over; a box with nothing in it starts at the start)")
    end

    -- a run as plain data and back (Jake: "can we save progress on the games? people are losing runs to logging out or dcing")
    do
        local function plain(v, seen)
            seen = seen or {}
            if type(v) == "function" or type(v) == "userdata" then return false end
            if type(v) ~= "table" or seen[v] then return true end
            seen[v] = true
            if getmetatable(v) then return false end
            for k, x in pairs(v) do
                if not plain(k, seen) or not plain(x, seen) then return false end
            end
            return true
        end
        local function play(r, steps)
            for _ = 1, steps do
                if r.state ~= "flying" then break end
                r:Step(0.02)
            end
        end
        local function gone(r)
            local n = 0
            for _, q in ipairs(r.pegs) do if q.gone then n = n + 1 end end
            return n
        end
        local a = Lode.Run.New(77, "mage")
        a.upgrades.rich, a.quota = 2, 1e9 -- (no floor cleared: shot after shot)
        a:Fire(0.35)
        play(a, 25) -- (a bomb in the air)
        local snap = Lode.Freeze(a)
        check(a.state == "flying" and plain(snap) and snap.rand == nil and snap.events == nil and snap.class == "mage" and snap.upgrades.rich == 2
            and snap.upgrades ~= a.upgrades and #snap.pegs == #a.pegs and snap.pegs[1] ~= a.pegs[1] and snap.rng.s == a.rng.s and #snap.balls == #a.balls,
            "saved runs: a run is copied as plain data, with a bomb in the air, and none of it the run's own tables")
        -- (as the saved file gives it back: a table met twice is two tables)
        local function flat(v)
            if type(v) ~= "table" then return v end
            local out = {}
            for k, x in pairs(v) do out[k] = flat(x) end
            return out
        end
        local b = Lode.Thaw(flat(snap), Lode.Run)
        check(getmetatable(b) == Lode.Run and b ~= snap and b.pegs ~= snap.pegs and type(b.rand) == "function" and b.events and #b.events == 0 and b.dirty == true
            and b:Has("rich") == 2 and b:Is("mage"), "saved runs: and comes back a run, a copy of what was saved")
        play(a, 3000)
        play(b, 3000)
        local same = a.state == b.state and a.ore == b.ore and a.total == b.total and a.bombs == b.bombs and gone(a) == gone(b) and a.rng.s == b.rng.s
        for _ = 1, 3 do
            if a.state == "aim" and b.state == "aim" then
                a:Fire(-0.5)
                b:Fire(-0.5)
                play(a, 3000)
                play(b, 3000)
            end
            same = same and a.state == b.state and a.ore == b.ore and a.total == b.total and a.bombs == b.bombs and gone(a) == gone(b) and a.rng.s == b.rng.s
        end
        check(same and a.shots >= 2 and gone(a) > 0, "saved runs: it plays on exactly as the run it was saved from does, shot for shot")
        check(snap.state == "flying" and snap.shots == 1, "saved runs: (what was saved is left as it was)")
        local shared = { 1 }
        local two = Lode.Freeze({ state = "aim", one = shared, other = { shared }, fn = function() end })
        check(two.one == two.other[1] and two.one ~= shared and two.one[1] == 1 and two.fn == nil, "saved runs: (a table met twice is still one table in the copy)")
        check(Lode.Thaw(nil, Lode.Run) == nil and Lode.Thaw({}, Lode.Run) == nil and Lode.Thaw({ state = "aim" }, Lode.Run) == nil, "saved runs: (nothing sensible saved, nothing back)")
        -- Siege's go the same way
        local sa = ns.Siege.Run.New(5)
        sa:Launch()
        for _ = 1, 40 do sa:Step(0.02, 300) end
        local ss = Lode.Freeze(sa)
        local sb = Lode.Thaw(ss, ns.Siege.Run)
        check(plain(ss) and getmetatable(sb) == ns.Siege.Run and sb.state == sa.state and #sb.bricks == #sa.bricks and sb.bricks ~= sa.bricks, "saved runs: a Siege run too")
        for _ = 1, 400 do
            sa:Step(0.02, 300)
            sb:Step(0.02, 300)
        end
        check(sa.state == sb.state and sa.score == sb.score and sa.left == sb.left and sa.lives == sb.lives and sa.rng.s == sb.rng.s
            and sa.balls[1] and sb.balls[1] and sa.balls[1].x == sb.balls[1].x, "saved runs: and it plays on exactly the same")
    end

    -- quotas climb; the seam changes every two floors
    check(Lode.Quota(1) == 450 and Lode.Quota(2) == 680 and Lode.Quota(3) > Lode.Quota(2) and Lode.Quota(7) % 10 == 0
        and Lode.Quota(10) > 15 * Lode.Quota(1), "lode: each floor wants half as much ore again")
    check(Lode.Ore(1)[2] == "Copper" and Lode.Ore(2)[2] == "Copper" and Lode.Ore(3)[2] == "Tin" and Lode.Ore(99)[2] == Lode.ORES[#Lode.ORES][2],
        "lode: the seam changes every two floors, down to the last")

    -- a floor's pegs
    do
        local pegs = Lode.Board(Lode.Rng(7))
        local kinds, inside, apart = {}, true, true
        for i, a in ipairs(pegs) do
            kinds[a.kind] = (kinds[a.kind] or 0) + 1
            if a.x < 30 or a.x > W - 30 or a.y < 90 or a.y > H - Lode.POCKET_H - 54 then inside = false end
            for j = i + 1, #pegs do
                local b = pegs[j]
                if (a.x - b.x) ^ 2 + (a.y - b.y) ^ 2 < (2 * Lode.PEG_R + 2 * Lode.BALL_R) ^ 2 then apart = false end
            end
        end
        check(#pegs == Lode.PEGS and kinds.keg == 3 and kinds.crystal == 2 and kinds.gold == 5 and kinds.ore == Lode.PEGS - 10,
            "lode: a floor has its ore, five gold veins, three kegs and two crystals")
        check(inside and apart, "lode: pegs stay clear of the walls, the mortar and the pockets, with room for a bomb between any two")
        local again, other = Lode.Board(Lode.Rng(7)), Lode.Board(Lode.Rng(8))
        local same, differs = true, false
        for i, a in ipairs(pegs) do
            if a.x ~= again[i].x or a.kind ~= again[i].kind then same = false end
            if a.x ~= other[i].x then differs = true end
        end
        check(same and differs, "lode: the same seed lays the same floor")
        local rich = Lode.Board(Lode.Rng(7), 9)
        local gold = 0
        for _, a in ipairs(rich) do if a.kind == "gold" then gold = gold + 1 end end
        check(gold == 9 and #rich == Lode.PEGS, "lode: more gold veins take ore's place")
    end

    -- a run starts on floor 1; a bomb drops where it's aimed
    local run = Run.New(11)
    check(run.floor == 1 and run.bombs == Lode.BOMBS and run.quota == 450 and run.ore == 0 and run.state == "aim" and #run.pegs == Lode.PEGS
        and run:OreValue() == 10 and run:GoldValue() == 50, "lode: a run starts on floor 1 with five bombs")
    run.pegs = {}
    check(run:Fire(9) == true and run.state == "flying" and run.bombs == Lode.BOMBS - 1
        and near(run.balls[1].vx, Lode.SPEED * math.sin(Lode.MAX_AIM), 1e-6) and run.balls[1].vy > 0 and run.balls[1].x == W / 2,
        "lode: a bomb drops from the mortar, never aimed higher than the limit")
    check(run:Fire(0) == false and run.bombs == Lode.BOMBS - 1 and #run.balls == 1, "lode: one shot at a time")
    -- with nothing in the way it bounces off the wall and lands, mining nothing
    local hitWall = false
    while run.state == "flying" do
        run:Tick(STEP)
        if run.balls[1] and run.balls[1].vx < 0 then hitWall = true end
        if run.balls[1] and (run.balls[1].x < Lode.BALL_R - 0.001 or run.balls[1].x > W - Lode.BALL_R + 0.001) then hitWall = "outside" end
    end
    check(hitWall == true and run.state == "aim" and run.ore == 0 and run.last.gain == 0 and #run.last.landed == 1 and #run.balls == 0,
        "lode: it bounces off the wall, stays on the board and lands")

    -- straight down onto one peg: mined once, bounced on three times, then it crumbles and the bomb lands in the middle pocket
    do
        local r = Run.New(11)
        local p = peg(W / 2, 300)
        r.pegs = { p }
        r:Fire(0)
        while r.state == "flying" and not p.lit do r:Tick(STEP) end
        local b = r.balls[1]
        check(p.lit and p.hits == 1 and not p.gone and b.vy < 0 and near(b.vx, 0) and b.ore == 10 and b.y < 300,
            "lode: a bomb bounces off a peg, which is mined")
        local speedIn = Lode.SPEED -- (it left the mortar at this, and gravity only adds)
        check(math.abs(b.vy) < (speedIn ^ 2 + 2 * Lode.GRAVITY * 300) ^ 0.5 * Lode.BOUNCE + 1, "lode: it loses speed on the bounce")
        local t = fly(r)
        check(p.hits == Lode.MAX_HITS and p.gone and r.state == "aim" and r.ore == 10 and r.total == 10 and r.last.gain == 10
            and r.last.landed[1].caught == false and r.last.landed[1].ore == 10 and t < 8,
            "lode: bounced on three times a peg crumbles; its ore is counted once, as mined")
    end

    -- a peg glanced once is still cleared away when the shot ends
    do
        local r = Run.New(11)
        local p = peg(W / 2 + 12, 300)
        r.pegs = { p }
        r:Fire(0)
        fly(r)
        check(p.lit and p.hits == 1 and p.gone and r.last.landed[1].ore == 10 and r.ore == 10,
            "lode: a peg hit once is mined and cleared away when the bomb lands")
    end

    -- what a bomb mined is banked as it lands, wherever that is
    do
        local r = Run.New(11)
        r.landed = {}
        local function land(x) local b = { x = x, y = H, ore = 7 } r:Land(b) return r.landed[#r.landed] end
        local a, m, z = land(30), land(W / 2), land(W - 30)
        check(a.gain == 7 and m.gain == 7 and z.gain == 7 and r.ore == 21 and r.total == 21 and not a.caught and not m.caught,
            "lode: ore counts as mined wherever the bomb lands (no pockets)")
    end

    -- a powder keg takes its neighbours with it, and the next keg along
    do
        local r = Run.New(11)
        local keg, a, keg2, b, far = peg(W / 2, 300, "keg"), peg(W / 2 + 20, 330), peg(W / 2 + 55, 300, "keg"), peg(W / 2 + 105, 300), peg(W / 2 + 220, 300)
        r.pegs = { keg, a, keg2, b, far }
        r:Fire(0)
        while r.state == "flying" and not keg.lit do r:Tick(STEP) end
        check(keg.gone and a.gone and keg2.gone and b.gone and not far.gone and not far.lit and r.balls[1].ore == 40 and #r.blasts == 2,
            "lode: a keg blows up nearby pegs, other kegs in turn, and the bomb gets the ore")
        fly(r)
        check(r.ore == 40 and not far.gone, "lode: (and lands with it)")
        r.upgrades.big = 2
        check(near(r:KegRadius(), Lode.KEG_R * 1.6), "lode: Big Kegs widens the blast")
    end

    -- a crystal splits the bomb; Twin Fuse splits it on its first peg
    do
        local r = Run.New(11)
        local c = peg(W / 2, 300, "crystal")
        r.pegs = { c }
        r:Fire(0)
        while r.state == "flying" and not c.lit do r:Tick(STEP) end
        check(c.gone and #r.balls == 2 and r.balls[2].vx ~= 0 and r.balls[2].ore == 0 and r.balls[1].ore == 10, "lode: a crystal splits your bomb")
        fly(r)
        check(#r.last.landed == 2 and r.ore == 10, "lode: both land, each with what it mined")
        local t = Run.New(11)
        local p = peg(W / 2, 300)
        t.upgrades.twin = 1
        t.pegs = { p }
        t:Fire(0)
        while t.state == "flying" and not p.lit do t:Tick(STEP) end
        check(#t.balls == 2, "lode: Twin Fuse splits a bomb on the first peg it hits")
        local _, _, most = fly(t)
        check(most == 2 and #t.last.landed == 2 and p.hits == Lode.MAX_HITS, "lode: once a shot, not on every peg")
        local many = Run.New(11)
        many.balls = {}
        for i = 1, Lode.MAX_BALLS do many.balls[i] = { x = 1, y = 1, vx = 1, vy = 1, ore = 0 } end
        many:Split(many.balls[1])
        check(#many.balls == Lode.MAX_BALLS, "lode: only so many bombs in the air at once")
    end

    -- what pegs are worth, and the upgrades that change it
    do
        local r = Run.New(11)
        local b = { ore = 0 }
        r:Mine(peg(1, 1, "gold"), b)
        check(b.ore == 50, "lode: a gold vein is worth five ore pegs")
        r.upgrades.fever, r.upgrades.rich = 1, 2
        b.ore = 0
        r:Mine(peg(1, 1, "gold"), b)
        r:Mine(peg(1, 1, "ore"), b)
        check(r:OreValue() == 16 and b.ore == 160 + 16, "lode: Rich Seams and Gold Fever raise them")
        local again = peg(1, 1)
        b.ore = 0
        r:Mine(again, b)
        r:Mine(again, b)
        check(b.ore == 16, "lode: a peg is mined once")
        r.upgrades.lucky = 1
        r.rand = function() return 0.05 end
        b.ore = 0
        local lucky = peg(1, 1)
        r:Mine(lucky, b)
        r.rand = function() return 0.5 end
        r:Mine(peg(1, 1), b)
        r:Mine(peg(1, 1, "gold"), b)
        check(lucky.lucky and b.ore == 32 + 16 + 160, "lode: Lucky Strike sometimes doubles an ore peg")
        r.rand = function() return 0.05 end
        b.ore = 0
        r:Mine(peg(1, 1, "gold"), b)
        r:Mine(peg(1, 1, "keg"), b)
        check(b.ore == 160 + 16, "lode: never a gold vein or a keg")
        r.floor = 5
        check(r:OreValue() == 10 + 8 + 6, "lode: ore is worth more the deeper you go")
    end

    -- reaching the quota: three upgrades to pick from, then the next floor
    do
        local r = Run.New(21)
        r.pegs = { peg(W / 2, 300) }
        r.quota = 10
        r:Fire(0)
        fly(r)
        local o = r.offers
        check(r.state == "choose" and r.cleared == 1 and #o == 3 and o[1] ~= o[2] and o[2] ~= o[3] and o[1] ~= o[3]
            and Lode.Spell(nil, o[1]) and Lode.Spell(nil, o[2]) and Lode.Spell(nil, o[3]), "lode: reaching the quota offers three different upgrades")
        check(r:Fire(0) == false and r:Choose(4) == false and r:Choose(0) == false and r.state == "choose", "lode: nothing else until one is picked")
        local distinct = true
        for seed = 1, 60 do
            local x = Run.New(seed):Offers()
            if #x ~= 3 or x[1] == x[2] or x[2] == x[3] or x[1] == x[3] then distinct = false end
        end
        check(distinct, "lode: the three offered are never the same one twice")
        local key = o[2]
        check(r:Choose(2) == true and r:Has(key) == 1 and r.floor == 2 and r.quota == Lode.Quota(2) and r.ore == 0 and r.total == 10
            and r.state == "aim" and #r.pegs == Lode.PEGS and r.bombs == Lode.BOMBS + r:Has("spare") and r.offers == nil,
            "lode: picking one goes down a floor, with a fresh board and bombs")
        -- Spare Bomb, Deep Pockets, Prospector
        local d = Run.New(21)
        d.upgrades.deep, d.upgrades.spare, d.upgrades.prospector = 1, 2, 1
        d.pegs = { peg(W / 2, 300) }
        d.quota = 10
        d:Fire(0)
        fly(d)
        local left = d.bombs
        d:Choose(1)
        local gold = 0
        for _, a in ipairs(d.pegs) do if a.kind == "gold" then gold = gold + 1 end end
        check(left == Lode.BOMBS - 1 and d.bombs == Lode.BOMBS + d:Has("spare") + left and gold == Lode.GOLD + 2 * d:Has("prospector"),
            "lode: Spare Bomb, Deep Pockets and Prospector do what they say on the next floor")
        -- upgrades taken as often as they can be aren't offered; with none left the run just goes on
        local m = Run.New(21)
        for _, u in ipairs(Lode.SPELLS.none) do m.upgrades[u[1]] = u[4] end
        m.upgrades.rich, m.upgrades.lucky = 1, 0
        local offers = m:Offers()
        table.sort(offers)
        check(#offers == 2 and offers[1] == "lucky" and offers[2] == "rich", "lode: an upgrade taken as often as it can be isn't offered")
        m.upgrades.rich, m.upgrades.lucky = Lode.Spell(nil, "rich")[4], Lode.Spell(nil, "lucky")[4]
        m.pegs = { peg(W / 2, 300) }
        m.quota = 0 -- (Multi-Shot's two bombs go either side of the one peg)
        m:Fire(0)
        fly(m)
        check(m.state == "aim" and m.floor == 2 and m.cleared == 1, "lode: with nothing left to offer the run goes straight down")
    end

    -- out of bombs short of the quota: the run is over
    do
        local r = Run.New(31)
        r.pegs = {}
        r.bombs = 1
        r:Fire(0.3)
        fly(r)
        check(r.state == "over" and r.cleared == 0 and r:Fire(0) == false, "lode: out of bombs short of the quota ends the run")
        ns.db.games.lode = nil
        check(Lode:Finish(r) == false and Lode.Saved().runs == 1 and Lode:Best().depth == 0, "lode: a run that cleared nothing is counted, not a best")
        check(Lode:Finish({ cleared = 3, total = 900 }) == true and Lode:Finish({ cleared = 3, total = 800 }) == false
            and Lode:Finish({ cleared = 3, total = 1000 }) == true and Lode:Finish({ cleared = 2, total = 99999 }) == false
            and Lode:Best().depth == 3 and Lode:Best().ore == 1000 and Lode.Saved().runs == 5,
            "lode: the deepest run is kept, more ore breaking a tie")
    end

    -- the wipe (Jake: "lets reset the poggle hiscores in next version"): a best from before it is forgotten, once
    do
        local keep = ns.db.games.lode
        ns.db.games.lode = { depth = 14, ore = 52000, runs = 31, class = "mage" }
        local w = Lode.Saved()
        check(w.depth == nil and w.ore == nil and next(w.bests) == nil and w.runs == 0 and w.class == "mage" and w.wipe == Lode.WIPE and Lode.WIPE == 1 and ns.db.games.lode == w,
            "lode wipe: a best from before the wipe is forgotten, and its runs (the class last picked is kept)")
        check(Lode:Finish({ cleared = 2, total = 300 }) == true and Lode:Best().depth == 2 and Lode:Best().ore == 300 and Lode.Saved().runs == 1,
            "lode wipe: once: a run made afterwards is kept")
        ns.db.games.lode = nil
        check(Lode.Saved().wipe == Lode.WIPE and Lode:Best().depth == 0, "lode wipe: (a new save has had it)")
        ns.db.games.lode = keep
        -- a save from 0.20.3 before the class boards (only ever on Jake's machine): its one best isn't any class's
        local before = ns.db.games.lode
        ns.db.games.lode = { depth = 6, ore = 900, runs = 4, wipe = Lode.WIPE }
        check(Lode.Saved().depth == nil and Lode.Saved().runs == 4 and Lode:Best("mage").depth == 0, "lode wipe: (a best from before the class boards is dropped)")
        ns.db.games.lode = before
    end

    -- a best for each class (Jake: "let's make the poggle leaderboard class specific")
    do
        local keep = ns.db.games.lode
        ns.db.games.lode = nil
        local old = Lode.share
        Lode.share = false
        check(Lode:Finish({ cleared = 4, total = 800, class = "mage" }) == true and Lode:Finish({ cleared = 2, total = 100, class = "rogue" }) == true
            and Lode:Finish({ cleared = 3, total = 9999, class = "mage" }) == false and Lode:Finish({ cleared = 2, total = 150, class = "rogue" }) == true
            and Lode:Best("mage").depth == 4 and Lode:Best("mage").ore == 800 and Lode:Best("rogue").depth == 2 and Lode:Best("rogue").ore == 150
            and Lode:Best("warrior").depth == 0 and Lode:Best().depth == 0 and Lode:Best("druid") == Lode:Best() and Lode.Saved().runs == 4,
            "lode classes: a best is kept for each class, a run with one class not counting against another")
        Lode.share = old
        ns.db.games.lode = keep
    end

    -- the guild's deepest runs: understood from this version, not shared until it's turned on
    do
        local me = Sync:Me()
        local mine = me .. ":mage"
        local def = Sync.collections.lodes
        check(count(Sync:Store("lodes")) == 0 and Lode:Publish() == false and Lode:Publish("druid") == false and count(Sync:Store("lodes")) == 0,
            "lode: a run without a class isn't shared")
        check(Lode:Finish({ cleared = 3, total = 1000, class = "mage" }) == true, "lode: (a Mage's best)")
        check(def ~= nil and def.code == "y" and Sync.collections.lode == nil and Lode.share == true and count(Sync:Store("lodes")) == 1 and Sync:Store("lodes")[mine]
            and Sync:Store("lodes")[mine].depth == 3 and Sync:Store("lodes")[mine].ore == 1000 and Sync:Store("lodes")[mine].class == "mage"
            and Lode:Publish("mage") == false,
            "lode: our best run with a class is shared with the guild as it's made, once")
        local now = ns.Now()
        local function rec(who, depth, ore, extra)
            local r = { id = who .. ":mage", rev = now, by = who, author = who, t = now, class = "mage", depth = depth, ore = ore }
            for k, v in pairs(extra or {}) do r[k] = v end
            return r
        end
        check(Sync:Apply(def, rec("Raider03-Realm", 6, 4000)) and Sync:Apply(def, rec("Raider04-Realm", 6, 5200))
            and Sync:Apply(def, rec("Raider05-Realm", 9, 100)), "lode: other addons' scores are taken")
        check(not Sync:Apply(def, rec("Raider06-Realm", 2, 5, { by = "Raider07-Realm" })) and not Sync:Apply(def, rec("Raider06-Realm", -1, 5))
            and not Sync:Apply(def, rec("Raider06-Realm", 2.5, 5)) and not Sync:Apply(def, rec("Raider06-Realm", 1000, 5))
            and not Sync:Apply(def, rec("Raider06-Realm", 2, -1)) and not Sync:Apply(def, rec("Raider06-Realm", 2, 5, { id = "Raider06-Realm:x" }))
            and not Sync:Apply(def, rec("Raider06-Realm", 2, 5, { id = "Raider06-Realm" })) and not Sync:Apply(def, rec("Raider06-Realm", 2, 5, { class = "rogue" }))
            and not Sync:Apply(def, rec("Raider06-Realm", 2, 5, { class = "druid", id = "Raider06-Realm:druid" })),
            "lode: someone else's, or one that makes no sense, is refused")
        Lode.share = false
        Lode:Best("mage").ore = 2000
        check(Lode:Publish("mage") == false and Sync:Store("lodes")[mine].ore == 1000, "lode: (with sharing switched off nothing is written)")
        Lode.share = true
        check(Lode:Publish("mage") == true and Sync:Store("lodes")[mine].depth == 3 and Sync:Store("lodes")[mine].ore == 2000 and Lode:Publish("mage") == false,
            "lode: a better best replaces it")
        local board = Lode:Leaderboard("mage")
        check(#board == 4 and board[1].author == "Raider05-Realm" and board[2].author == "Raider04-Realm" and board[3].author == "Raider03-Realm"
            and board[4].author == me, "lode: deepest first, then most ore")
        -- another class is another record, on another board
        check(Lode:Finish({ cleared = 1, total = 50, class = "hunter" }) == true and count(Sync:Store("lodes")) == 5
            and Sync:Store("lodes")[me .. ":hunter"].depth == 1 and Sync:Store("lodes")[mine].depth == 3
            and #Lode:Leaderboard("hunter") == 1 and Lode:Leaderboard("hunter")[1].author == me and #Lode:Leaderboard("mage") == 4
            and #Lode:Leaderboard("warrior") == 0 and #Lode:Leaderboard() == 0,
            "lode classes: each class has a record and a board of its own")
        Lode.Saved().bests.mage, Lode.Saved().bests.hunter = nil, nil
        for id in pairs(Sync:Store("lodes")) do Sync:Store("lodes")[id] = nil end
        Sync.index = nil
        STUB.sent = {}
    end

    -- every shot ends, whatever the aim and the upgrades, and nothing leaves the board
    do
        local longest, allInside, mostBalls, whole = 0, true, 0, true
        for seed = 1, 12 do
            local r = Run.New(seed * 97)
            r.upgrades.twin, r.upgrades.rubber, r.upgrades.big = 1, 3, 3
            r.quota = 1e9
            r.bombs = 4
            for shot = 1, 4 do
                r:Fire((shot * 0.37 + seed * 0.21) % (2 * Lode.MAX_AIM) - Lode.MAX_AIM)
                local t, inside, most = fly(r, 40)
                longest, mostBalls = math.max(longest, t), math.max(mostBalls, most)
                if not inside or r.state == "flying" then allInside = false end
                if r.ore ~= math.floor(r.ore) or r.ore < 0 then whole = false end
            end
            if r.state ~= "over" then allInside = false end
        end
        check(allInside and longest <= Lode.SHOT_CAP + 0.1 and mostBalls <= Lode.MAX_BALLS and whole,
            "lode: every shot ends in time with its bombs on the board, however it's aimed")
    end

    -- the same seed, aims and picks play the same run
    do
        local function play(seed)
            local r = Run.New(seed)
            local n = 0
            while r.state ~= "over" and n < 60 do
                if r.state == "choose" then r:Choose(1) else r:Fire(((n * 0.61) % 1.6) - 0.8) fly(r) end
                n = n + 1
            end
            return r
        end
        local a, b, c = play(5), play(5), play(6)
        check(a.total == b.total and a.cleared == b.cleared and a.floor == b.floor and a.shots == b.shots
            and (a.total ~= c.total or a.shots ~= c.shots or a.pegs[1].x ~= c.pegs[1].x), "lode: the same seed, aims and picks play out the same")
    end

    -- the aiming dots follow the bomb's path until its first peg
    do
        local r = Run.New(11)
        r.pegs = { peg(W / 2, 200) }
        local dots = r:Preview(0, 14, 0.045)
        local ok = #dots > 0 and #dots < 14
        for i, d in ipairs(dots) do
            if not near(d.x, W / 2) or d.y >= 200 - Lode.PEG_R - Lode.BALL_R + 0.01 or (i > 1 and d.y <= dots[i - 1].y) then ok = false end
        end
        check(ok, "lode: the aiming dots run down from the mortar and stop at the first peg")
        r.pegs = {}
        local wide = r:Preview(Lode.MAX_AIM, 14, 0.045)
        local inside = #wide > 3
        for _, d in ipairs(wide) do if d.x < Lode.BALL_R - 0.01 or d.x > W - Lode.BALL_R + 0.01 or d.y > H then inside = false end end
        check(inside and wide[1].x > W / 2 and #r:Preview(0, 5, 0.045) == 5, "lode: they bend off the walls and stay on the board")
    end

    check(Lode.Commas(999) == "999" and Lode.Commas(1000) == "1,000" and Lode.Commas(1234567) == "1,234,567" and Lode.Commas(0) == "0",
        "lode: big numbers get their commas")

    -- on screen: its own tab on Games, /pog motherlode
    do
        local Games, UI = ns.Games, ns.UI
        ns.Editor:ShowTab("home")
        ns.db.games.lode = nil
        Lode.run = nil
        SlashCmdList.POGRAID("poggle")
        local view = Games.views.lode
        check(ns.Editor.currentTab == "games" and Games.mode == "lode" and view and view:IsVisible() and Games.modeTabs.lode.selected
            and not Games.board:IsShown() and not Games.views.gems:IsShown(), "lode: /pog poggle opens its tab on Games")
        local found
        for i, m in ipairs(Games.MODES) do if m.key == "lode" then found = i end end
        check(found == 4 and Games.MODES[3].key == "gems" and Games.MODES[5].key == "siege" and Games.MODES[6].key == "duels"
            and Games.MODES[found].label == "Poggle", "lode: after Gem Cutter, before Siege and Ranked Duels")
        local board, side, o = Lode.board, Lode.side, Lode.overlay
        -- before a run: how to play, and Start run
        check(o:IsShown() and o.title:GetText() == "Poggle" and side.title:GetText() == "Poggle" and o.start:IsShown() and o.start.label:GetText() == "Start run"
            and o.sub:GetText():find("in the bucket", 1, true) and not o.tiles[1]:IsShown() and not o.classes[1]:IsShown() and side.best:GetText() == "No runs yet"
            and side.newRun.label:GetText() == "Start run", "lode: before a run it says how to play")
        -- layout: the board from the page's left edge, the run beside it, both to the bottom margin
        local pl, pt = STUB.rect(Games.page)
        local bl, bt, bw, bh = STUB.rect(board)
        local sl, st, sw, sh = STUB.rect(side)
        check(near(bl - pl, 12) and bw == Lode.W and bh == Lode.H and near(sl - (bl + bw), 8) and near(sl + sw, pl + 890) and near(st, bt)
            and near(sh, bh) and near(pt - (bt - bh), ns.PAGE_H - 12), "lode layout: the board and the run card fill the page side by side")
        local okPockets = Lode.pockets == nil and Lode.cart ~= nil and not Lode.cart:IsShown()
        for i, p in ipairs({}) do
            local l, t, w, h = STUB.rect(p)
            if not near(l - bl, (i - 1) * Lode.W / 5) or not near(w, Lode.W / 5) or not near(t - h, bt - bh) or h ~= Lode.POCKET_H then okPockets = false end
        end
        check(okPockets, "lode layout: no pockets any more, and no cart before a run")
        local t1l, t1t, tw, th = STUB.rect(o.tiles[1])
        local t3l = STUB.rect(o.tiles[3])
        check(near(t1l - bl, (bl + bw) - (t3l + tw)) and near(STUB.rect(o.tiles[2]) - (t1l + tw), Lode.layout.TILE_GAP) and t1l > bl
            and t1t - th > bt - bh + Lode.POCKET_H, "lode layout: the three upgrade tiles are centred on the board")

        -- Start run
        startRun(o)
        local run = Lode.run
        check(run and run.state == "aim" and not o:IsShown() and side.floor:GetText() == "1" and side.ore:GetText() == "0 / 450"
            and side.bombs:GetText() == "5" and side.seam:GetText() == "Copper seam" and side.noUps:IsShown() and Lode.mortar:IsShown(),
            "lode: Start run lays out floor 1")
        local shown = 0
        for i, art in ipairs(Lode.pegArt) do
            if art.icon:IsShown() then
                shown = shown + 1
                local l, t, w, h = STUB.rect(art.icon)
                if not near(l + w / 2 - bl, run.pegs[i].x, 0.01) or not near(bt - (t - h / 2), run.pegs[i].y, 0.01) then shown = -999 end
            end
        end
        local anOre
        for i, a in ipairs(run.pegs) do if a.kind == "ore" then anOre = anOre or i end end
        check(shown == Lode.PEGS and Lode.pegArt[1].icon:GetTexture() == Lode.PegIcon(run.pegs[1].kind, 1) and not Lode.pegArt[anOre].glow:IsShown(),
            "lode: every peg is drawn where it is, with its picture")
        -- aiming with the mouse: dots along the path; a click drops the bomb
        STUB.cursorX, STUB.cursorY = bl + W / 2 + 100, bt - (Lode.LAUNCH_Y + 300)
        check(near(Lode:AimAngle(), math.atan2(100, 300), 1e-9), "lode: the aim is from the mortar to the mouse")
        STUB.cursorX, STUB.cursorY = bl + W / 2 + 500, bt + 40
        check(near(Lode:AimAngle(), Lode.MAX_AIM), "lode: (never above the limit)")
        STUB.cursorX, STUB.cursorY = bl + W / 2 + 100, bt - (Lode.LAUNCH_Y + 300)
        STUB.Script(board, "OnUpdate", 0.016)
        local waiting = Lode.ballArt[#Lode.ballArt]
        local wl, wt, ww, wh = STUB.rect(waiting)
        check(Lode.dots[1]:IsShown() and waiting:IsShown() and near(wl + ww / 2 - bl, W / 2) and near(bt - (wt - wh / 2), Lode.LAUNCH_Y)
            and not Lode.ballArt[1]:IsShown(), "lode: aiming shows the path in dots and a bomb waiting in the mortar")
        run.quota = 1e9
        STUB.Script(board, "OnClick")
        check(run.state == "flying" and run.bombs == 4 and side.bombs:GetText() == "4" and not Lode.dots[1]:IsShown() and not waiting:IsShown(),
            "lode: a click drops it")
        STUB.Script(board, "OnClick")
        check(run.bombs == 4 and #run.balls >= 1, "lode: clicking while it's in the air does nothing")
        STUB.Script(board, "OnUpdate", 0.016)
        local al, at, aw, ah = STUB.rect(Lode.ballArt[1])
        check(Lode.ballArt[1]:IsShown() and near(al + aw / 2 - bl, run.balls[1].x, 0.01) and near(bt - (at - ah / 2), run.balls[1].y, 0.01),
            "lode: the bomb is drawn where it is")
        for _ = 1, 3000 do
            if run.state ~= "flying" then break end
            STUB.Script(board, "OnUpdate", 0.02)
        end
        check(run.state == "aim" and not Lode.ballArt[1]:IsShown() and Lode.message:GetText() ~= "" and waiting:IsShown()
            and side.ore:GetText() == Lode.Commas(run.ore) .. " / " .. Lode.Commas(run.quota), "lode: when it lands the card and the message catch up")
        -- (a mined peg fades away over a moment)
        local fadingNow = 0
        for i, a in ipairs(run.pegs) do
            if a.gone and Lode.pegArt[i].icon:IsShown() and Lode.pegArt[i].fading then fadingNow = fadingNow + 1 end
        end
        for _ = 1, 6 do STUB.Script(board, "OnUpdate", 0.1) end
        local gone, hidden = 0, 0
        for i, a in ipairs(run.pegs) do
            if a.gone then gone = gone + 1 end
            if not Lode.pegArt[i].icon:IsShown() then hidden = hidden + 1 end
        end
        check(gone == hidden and gone > 0 and fadingNow > 0, "lode: mined pegs fade off the board")
        -- New run in the middle of one: straight to the class picker (0.20.0: it asked "Sure?" first)
        STUB.Script(side.newRun, "OnClick")
        check(not side.newRun.armed and side.newRun.label:GetText() == "New run", "lode: New run doesn't ask twice")
        check(Lode.run == run and Lode.picking and o:IsShown() and o.title:GetText() == "Pick a class" and o.classes[4]:IsShown(), "lode: which asks for a class")         if Lode.picking then Lode:NewRun(nil, false) end         check(Lode.run ~= run and Lode.run.floor == 1 and Lode.run.shots == 0 and not Lode.picking, "lode: and starts over")

        -- clearing a floor: three tiles; picking one goes down
        run = Lode.run
        run.pegs = { peg(W / 2, 300) }
        run.quota = 10
        run.dirty = true
        STUB.cursorX, STUB.cursorY = bl + W / 2, bt - 400
        STUB.Script(board, "OnUpdate", 0.016)
        STUB.sounds = {}
        STUB.Script(board, "OnClick")
        for _ = 1, 3000 do
            if run.state ~= "flying" then break end
            STUB.Script(board, "OnUpdate", 0.02)
        end
        check(run.state == "choose" and o:IsShown() and o.title:GetText() == "Floor 1 cleared" and not o.start:IsShown()
            and o.tiles[1]:IsShown() and o.tiles[2]:IsShown() and o.tiles[3]:IsShown()
            and o.tiles[1].name:GetText() == Lode.Spell(nil, run.offers[1])[2] and o.tiles[3].desc:GetText() == Lode.Spell(nil, run.offers[3])[3]
            and STUB.sounds[#STUB.sounds] == SOUNDKIT.IG_QUEST_LIST_COMPLETE, "lode: a cleared floor shows three upgrades to pick from")
        check(Lode.message:GetText() == "+10 ore." and Lode.cart:IsShown() and not Lode.cart.flash:IsShown(),
            "lode: the message says what the bomb did")
        STUB.Script(board, "OnClick")
        check(run.state == "choose", "lode: (the board doesn't take shots under the tiles)")
        local picked = run.offers[2]
        STUB.Script(o.tiles[2], "OnClick")
        check(run.state == "aim" and run.floor == 2 and run:Has(picked) == 1 and not o:IsShown() and side.floor:GetText() == "2"
            and side.ups[1]:IsShown() and side.ups[1].name:GetText() == Lode.Spell(nil, picked)[2] and not side.noUps:IsShown()
            and not side.ups[2]:IsShown() and side.ore:GetText() == "0 / " .. Lode.Commas(Lode.Quota(2)), "lode: picking one goes down a floor and lists it")
        STUB.Script(side.ups[1], "OnEnter")
        check(GameTooltip.shown and GameTooltip.lines[1] == Lode.Spell(nil, picked)[2], "lode: hovering an upgrade says what it does")
        STUB.Script(side.ups[1], "OnLeave")
        local fillW = side.bar.fill:GetWidth()
        check(fillW <= 1.01, "lode: the quota bar starts empty")

        -- the run ending
        run.pegs = {}
        run.bombs = 1
        run.dirty = true
        STUB.Script(board, "OnUpdate", 0.016)
        STUB.Script(board, "OnClick")
        for _ = 1, 3000 do
            if run.state ~= "flying" then break end
            STUB.Script(board, "OnUpdate", 0.02)
        end
        check(run.state == "over" and o:IsShown() and o.title:GetText() == "New best!" and o.start:IsShown() and o.start.label:GetText() == "New run"
            and o.sub:GetText() == "Cleared 1 floor, 10 ore mined. Floor 2 needed 680." and not o.tiles[1]:IsShown()
            and Lode.Saved().runs == 1 and Lode:Best().depth == 1 and side.best:GetText() == "Best: floor 1, 10 ore",
            "lode: the run over, how it went, and our best kept")
        startRun(o)
        check(Lode.run ~= run and Lode.run.state == "aim" and not o:IsShown() and Lode.message:GetText() == "", "lode: New run from there starts again")
        -- a worse run doesn't call itself a best
        run = Lode.run
        run.pegs = {}
        run.bombs = 1
        run.dirty = true
        STUB.Script(board, "OnUpdate", 0.016)
        STUB.Script(board, "OnClick")
        for _ = 1, 3000 do
            if run.state ~= "flying" then break end
            STUB.Script(board, "OnUpdate", 0.02)
        end
        check(run.state == "over" and o.title:GetText() == "Out of bombs" and o.sub:GetText():find("Cleared 0 floors", 1, true)
            and Lode.Saved().runs == 2 and Lode:Best().depth == 1, "lode: a run that isn't our deepest says so")
        -- how it looks and feels (0.16.9, Jake: "more visually appealing", "the ball could be brighter"): a mine behind
        -- the board, a glowing bomb with sparks, numbers floating off what's mined, pops, blasts and a peg count
        do
            check(Lode.boardArt ~= nil and Lode.depth.__gradient ~= nil and board.artAlpha == Lode.ART_ALPHA,
                "lode looks: a faint picture of the mine behind the board, darker toward the bottom")
            check(Lode.cart.rim ~= nil and #Lode.cart.wheels == 2
                and Lode.cart.flash ~= nil, "lode looks: a mine cart with a gold rim and two wheels")
            Lode:NewRun(77)
            local r = Lode.run
            -- a keg with five pegs round it, straight under the mortar
            local keg, gold = peg(W / 2, 300, "keg"), peg(W / 2 - 40, 320, "gold")
            r.pegs = { keg, peg(W / 2 + 20, 330), gold, peg(W / 2 + 45, 300), peg(W / 2 - 45, 290), peg(W / 2, 350) }
            r.quota = 1e9
            r.dirty = true
            STUB.cursorX, STUB.cursorY = bl + W / 2, bt - 400
            STUB.Script(board, "OnUpdate", 0.016)
            local waiting = Lode.ballArt[#Lode.ballArt]
            check(waiting:IsShown() and waiting.glow:IsShown() and waiting.hot:IsShown() and waiting.glow.__blend == "ADD" and Lode.mortarGlow:IsShown()
                and waiting.__vertex[1] == 1 and waiting.__vertex[2] > 0.6, "lode looks: the bomb is a bright core in a glow")
            local shownPips = 0
            for _, pip in ipairs(side.pips) do if pip:IsShown() then shownPips = shownPips + 1 end end
            check(shownPips == r.bombs, "lode looks: a pip for every bomb left")
            -- a click that misses the board still drops the bomb while aiming, even off the window (Jake)
            local c = Lode.catcher
            local cl, ct, cw, ch = STUB.rect(c)
            local CATCH = Lode.layout.CATCH
            check(c:IsShown() and near(bl - cl, CATCH.side) and near(ct, bt) and near((cl + cw) - (sl + sw), CATCH.side)
                and near((bt - bh) - (ct - ch), CATCH.bottom) and CATCH.side >= 250 and c:GetFrameLevel() < board:GetFrameLevel() and c:GetFrameLevel() < side:GetFrameLevel(),
                "lode: while aiming, clicks are caught well to either side of the window and below it (never above the board)")
            STUB.sounds = {}
            STUB.Script(c, "OnClick")
            check(r.state == "flying" and r.bombs == Lode.BOMBS - 1 and not c:IsShown() and not Lode.mortarGlow:IsShown(),
                "lode: a click off the board drops the bomb; with one in the air the world gets its clicks back")
            STUB.Script(c, "OnClick")
            check(r.bombs == Lode.BOMBS - 1, "lode: (nothing more while it flies)")
            -- sparks behind it
            for _ = 1, 3 do STUB.Script(board, "OnUpdate", 0.016) end
            local art = Lode.ballArt[1]
            local tl, tt, tw, th = STUB.rect(art.trail[1])
            check(art:IsShown() and art.glow:IsShown() and art.hot:IsShown() and art.trail[1]:IsShown() and art.trail[2]:IsShown()
                and not art.trail[3]:IsShown() and near(tl + tw / 2 - bl, r.balls[1].x, 0.01) and bt - (tt - th / 2) < r.balls[1].y
                and #art.trail == Lode.layout.TRAIL, "lode looks: sparks trail behind the bomb")
            -- the keg goes up: a ring spreads, a number floats off everything mined, the count climbs, a word of praise
            for _ = 1, 600 do
                if keg.lit then break end
                STUB.Script(board, "OnUpdate", 0.01)
            end
            local texts, sizes = {}, {}
            for _, f in ipairs(Lode.floats) do
                if f:IsShown() then
                    texts[f:GetText()] = (texts[f:GetText()] or 0) + 1
                    sizes[f:GetText()] = f.__fontSize
                end
            end
            check(keg.lit and r.pegsHit == 6 and texts["+10"] == 5 and texts["+50"] == 1 and sizes["+50"] > sizes["+10"] and #r.events == 0,
                "lode looks: a number floats off every peg mined, bigger for gold")
            local ring
            for _, x in ipairs(Lode.rings) do if x:IsShown() then ring = x end end
            check(ring and ring.__blend == "ADD" and Lode.combo:IsShown() and Lode.combo:GetText() == "6 pegs"
                and texts[Lode.PRAISE[6]] == 1 and sizes[Lode.PRAISE[6]] >= 20, "lode looks: a keg's blast spreads in a ring, the pegs are counted, six earns a word")
            local ringW = ring:GetWidth()
            STUB.Script(board, "OnUpdate", 0.1)
            check(ring:GetWidth() > ringW and ring:GetAlpha() < 1, "lode looks: (the ring grows and fades)")
            -- landing: the pocket pays out in a big number, with a coin sound
            for _ = 1, 3000 do
                if r.state ~= "flying" then break end
                STUB.Script(board, "OnUpdate", 0.02)
            end
            local payout
            for _, f in ipairs(Lode.floats) do if f:IsShown() and f:GetText() == "+100" then payout = f end end
            local coin = false
            for _, id in ipairs(STUB.sounds) do if id == SOUNDKIT.LOOT_WINDOW_COIN_SOUND then coin = true end end
            check(r.state == "aim" and r.ore == 100 and payout and payout.__fontSize >= 16 and coin
                and not Lode.combo:IsShown() and not art:IsShown() and not art.glow:IsShown() and not art.trail[1]:IsShown() and c:IsShown(),
                "lode looks: the haul is banked in a big number and a coin sound; the bomb and its sparks are gone")
            for _ = 1, 30 do STUB.Script(board, "OnUpdate", 0.1) end
            local lingering = false
            for _, f in ipairs(Lode.floats) do if f:IsShown() then lingering = true end end
            for _, ring in ipairs(Lode.rings) do if ring:IsShown() then lingering = true end end
            check(not lingering, "lode looks: the numbers and rings fade away")
            -- a peg that's hit: it lights up and its ring jumps
            local p = peg(W / 2, 300)
            r.pegs = { p }
            r.dirty = true
            STUB.Script(board, "OnUpdate", 0.016)
            STUB.Script(board, "OnClick")
            for _ = 1, 600 do
                if p.lit then break end
                STUB.Script(board, "OnUpdate", 0.01)
            end
            local pa = Lode.artOf[p]
            STUB.Script(board, "OnUpdate", 0.05)
            check(pa == Lode.pegArt[1] and pa.glow:IsShown() and pa.flash:IsShown() and pa.shadow:IsShown() and pa.ring:GetWidth() > 2 * Lode.PEG_R + 6 + 3,
                "lode looks: a peg that's hit lights up and its ring jumps")
            STUB.Script(board, "OnUpdate", Lode.layout.POP)
            check(near(pa.ring:GetWidth(), 2 * Lode.PEG_R + 6) and pa.pop == nil, "lode looks: and settles back")
            for _ = 1, 3000 do
                if r.state ~= "flying" then break end
                STUB.Script(board, "OnUpdate", 0.02)
            end
            check(pa.icon:GetAlpha() < 1 or not pa.icon:IsShown(), "lode looks: a mined peg fades out")
            for _ = 1, 5 do STUB.Script(board, "OnUpdate", 0.1) end
            check(not pa.icon:IsShown() and not pa.shadow:IsShown() and not pa.glow:IsShown() and pa.fading == nil, "lode looks: and is gone")
            -- the next floor's pegs are at full strength again, on the same art
            r.pegs = { peg(100, 200) }
            r.dirty = true
            STUB.Script(board, "OnUpdate", 0.016)
            for _ = 1, 10 do STUB.Script(board, "OnUpdate", 0.1) end
            check(Lode.pegArt[1].icon:IsShown() and Lode.pegArt[1].icon:GetAlpha() == 1 and not Lode.pegArt[1].glow:IsShown(), "lode looks: a new peg on that spot is solid again")
            -- upgrades have pictures, on the tiles and in the list
            r.pegs = { peg(W / 2, 300) }
            r.quota = 1
            r.dirty = true
            STUB.Script(board, "OnUpdate", 0.016)
            STUB.Script(board, "OnClick")
            for _ = 1, 3000 do
                if r.state ~= "flying" then break end
                STUB.Script(board, "OnUpdate", 0.02)
            end
            local first = r.offers[1]
            check(r.state == "choose" and o.tiles[1].icon:GetTexture() == Lode.UpgradeIcon(first) and Lode.UpgradeIcon(first) ~= nil
                and not c:IsShown(), "lode looks: each upgrade tile has its picture")
            STUB.Script(o.tiles[1], "OnClick")
            check(side.ups[1].icon:GetTexture() == Lode.UpgradeIcon(first), "lode looks: and so does the list")
            -- polish (0.16.9, Jake: "go a little deeper on the design and polish it")
            do
                local L = Lode.layout
                Lode:NewRun(91)
                local q = Lode.run
                -- a new floor's pegs fade in, the top rows first
                local low, high, gold, ore
                for i, a in ipairs(q.pegs) do
                    if not high or a.y < q.pegs[high].y then high = i end
                    if not low or a.y > q.pegs[low].y then low = i end
                    if a.kind == "gold" then gold = gold or i end
                    if a.kind == "ore" then ore = ore or i end
                end
                check(Lode.pegArt[low].icon:IsShown() and Lode.pegArt[low].icon:GetAlpha() == 0 and Lode.pegArt[high].icon:GetAlpha() == 0,
                    "lode polish: a new floor's pegs start unseen")
                STUB.Script(board, "OnUpdate", 0.35)
                check(Lode.pegArt[high].icon:GetAlpha() == 1 and Lode.pegArt[low].icon:GetAlpha() < 0.5, "lode polish: and fade in, the top rows first")
                for _ = 1, 8 do STUB.Script(board, "OnUpdate", 0.1) end
                check(Lode.pegArt[low].icon:GetAlpha() == 1 and Lode.pegArt[low].appear == nil and Lode.pegArt[low].ring:GetAlpha() == 1, "lode polish: until all are solid")
                -- gold, kegs and crystals breathe; plain ore doesn't glow at rest
                local g1 = Lode.pegArt[gold].glow:GetAlpha()
                STUB.Script(board, "OnUpdate", 0.4)
                local g2 = Lode.pegArt[gold].glow:GetAlpha()
                check(Lode.pegArt[gold].glow:IsShown() and g1 ~= g2 and g1 > 0 and g1 <= L.IDLE_GLOW and g2 > 0 and g2 <= L.IDLE_GLOW
                    and not Lode.pegArt[ore].glow:IsShown() and Lode.pegArt[1].glow:IsShown(), "lode polish: gold, kegs and crystals glow softly, and it moves")
                -- the mortar: a dark bowl in a gold ring, its barrel turned to the aim
                STUB.cursorX, STUB.cursorY = bl + W / 2 + 100, bt - (Lode.LAUNCH_Y + 300)
                STUB.Script(board, "OnUpdate", 0.016)
                local a = math.atan2(100, 300)
                local rl, rt, rw, rh = STUB.rect(Lode.barrel)
                check(near(Lode.barrelAngle, a, 1e-9) and Lode.barrel.__rotation == Lode.barrelAngle and Lode.barrel:IsShown() and Lode.mortar:IsShown()
                    and Lode.mortarRing:IsShown() and near(rl + rw / 2 - bl, W / 2 + 15 * math.sin(a), 0.01)
                    and near(bt - (rt - rh / 2), Lode.LAUNCH_Y + 15 * math.cos(a), 0.01) and Lode.mortar.__texture == ns.MEDIA .. "disc",
                    "lode polish: the mortar's barrel turns to where the bomb will go")
                -- how far to the quota: along the top of the board and on the card, in words too
                q.ore = 225
                q.dirty = true
                STUB.Script(board, "OnUpdate", 0.016)
                check(near(Lode.topBar.fill:GetWidth(), (W - 2) / 2) and near(side.bar.fill:GetWidth(), (L.SIDE_W - 24) / 2) and Lode.topBar:IsShown()
                    and side.togo:GetText() == "225 to go" and side.ore:GetText() == "225 / 450", "lode polish: the quota fills along the top of the board and on the card")
                q.ore = 450
                q.dirty = true
                STUB.Script(board, "OnUpdate", 0.016)
                check(side.togo:GetText() == "Quota hit!" and Lode.topBar.fill.__color[1] == 0.45 and side.bar.fill.__color[1] == 0.45
                    and near(Lode.topBar.fill:GetWidth(), W - 2), "lode polish: both turn green at the quota")
                q.ore = 0
                -- the run card: the floor big, the seam's ore, and what the pegs do
                q.dirty = true
                STUB.Script(board, "OnUpdate", 0.016)
                check(side.floor:GetText() == "1" and side.floor.__fontSize >= 28 and side.floorLabel:GetText() == "FLOOR"
                    and side.seamIcon:IsShown() and side.seamIcon:GetTexture() == Lode.PegIcon("ore", 1), "lode polish: the floor in big figures, with the seam's ore")
                local lg = side.legend
                check(#lg == 4 and lg[1].name:GetText() == "Copper ore" and lg[1].what:GetText() == "+10" and lg[2].name:GetText() == "Gold vein"
                    and lg[2].what:GetText() == "+50" and lg[3].name:GetText() == "Powder keg" and lg[3].what:GetText() == "blows up nearby pegs"
                    and lg[4].name:GetText() == "Crystal" and lg[4].what:GetText() == "splits your bomb"
                    and lg[2].icon:GetTexture() == Lode.PegIcon("gold", 1) and lg[1]:IsShown(), "lode polish: the card says what each peg does and is worth")
                q.upgrades.rich, q.upgrades.fever = 1, 1
                q.floor = 3
                q.dirty = true
                STUB.Script(board, "OnUpdate", 0.016)
                check(lg[1].name:GetText() == "Tin ore" and lg[1].what:GetText() == "+17" and lg[2].what:GetText() == "+170"
                    and lg[1].icon:GetTexture() == Lode.PegIcon("ore", 3), "lode polish: worth what it is now, on this floor with these upgrades")
                -- it all fits: the legend above the foot, the upgrades above the legend (which gives way if they ever reach it)
                local _, l4t, _, l4h = STUB.rect(lg[4])
                local _, ltt = STUB.rect(side.legendTitle)
                local _, nt = STUB.rect(side.newRun)
                local _, u2t, _, u2h = STUB.rect(side.ups[2])
                check(l4t - l4h >= (st - sh) + L.FOOT_H and nt < l4t - l4h and u2t - u2h > ltt, "lode polish: upgrades, then the pegs, then the foot")
                local n = 0
                for _, u in ipairs(Lode.SPELLS.none) do
                    n = n + 1
                    q.upgrades[u[1]] = n <= 8 and 1 or nil
                end
                q.dirty = true
                STUB.Script(board, "OnUpdate", 0.016)
                local _, u8t, _, u8h = STUB.rect(side.ups[8])
                local _, lrt = STUB.rect(side.legendRule)
                check(side.ups[8]:IsShown() and not side.ups[9]:IsShown() and lg[1]:IsShown() and u8t - u8h >= lrt, "lode polish: eight upgrades still clear the legend")
                q.upgrades[Lode.SPELLS.none[9][1]] = 1
                q.dirty = true
                STUB.Script(board, "OnUpdate", 0.016)
                check(side.ups[9]:IsShown() and not lg[1]:IsShown() and not side.legendTitle:IsShown() and not side.legendRule:IsShown(),
                    "lode polish: with more than that the legend gives way")
                q.upgrades, q.floor = {}, 1
                -- a hit peg keeps its picture: a halo and a light wash, not a white disc
                local hp = peg(W / 2, 300)
                q.pegs = { hp }
                q.quota = 1e9
                q.dirty = true
                STUB.cursorX, STUB.cursorY = bl + W / 2, bt - 400
                for _ = 1, 10 do STUB.Script(board, "OnUpdate", 0.1) end
                STUB.Script(board, "OnClick")
                for _ = 1, 600 do
                    if hp.lit then break end
                    STUB.Script(board, "OnUpdate", 0.01)
                end
                STUB.Script(board, "OnUpdate", 0.01)
                local ha = Lode.artOf[hp]
                check(ha.icon:IsShown() and ha.icon:GetAlpha() == 1 and near(ha.glow:GetAlpha(), L.LIT_GLOW) and L.LIT_GLOW <= 0.6 and ha.flash:IsShown()
                    and ha.flash.__vertex[4] <= 0.2 and ha.ring.__vertex[1] == 1, "lode polish: a hit peg keeps its picture under a halo, not a white disc")
                for _ = 1, 3000 do
                    if q.state ~= "flying" then break end
                    STUB.Script(board, "OnUpdate", 0.02)
                end
                -- a keg lights the whole board up for a moment
                local kg = peg(W / 2, 300, "keg")
                q.pegs = { kg }
                q.dirty = true
                for _ = 1, 10 do STUB.Script(board, "OnUpdate", 0.1) end
                STUB.Script(board, "OnClick")
                for _ = 1, 600 do
                    if kg.lit then break end
                    STUB.Script(board, "OnUpdate", 0.01)
                end
                check(Lode.flash:IsShown() and Lode.flash:GetAlpha() > 0 and Lode.flash:GetAlpha() <= 0.2 and Lode.flash.__blend == "ADD",
                    "lode polish: a keg lights the board up for a moment")
                STUB.Script(board, "OnUpdate", 0.3)
                check(not Lode.flash:IsShown(), "lode polish: (and it's gone)")
                for _ = 1, 3000 do
                    if q.state ~= "flying" then break end
                    STUB.Script(board, "OnUpdate", 0.02)
                end
                check(Lode.walls[1].__gradient ~= nil and Lode.walls[2].__gradient ~= nil,
                    "lode polish: the walls fall into shadow")
            end

            -- what the rules report for the screen to show
            local pr = Run.New(11)
            local k2, n2 = peg(W / 2, 300, "keg"), peg(W / 2 + 20, 330)
            pr.pegs = { k2, n2 }
            pr:Fire(0)
            while pr.state == "flying" and not k2.lit do pr:Tick(STEP) end
            local kinds = {}
            for _, e in ipairs(pr.events) do kinds[e.kind] = (kinds[e.kind] or 0) + 1 end
            check(kinds.mine == 2 and kinds.blast == 1 and kinds.land == nil and pr.pegsHit == 2 and pr.events[1].ref == k2 and pr.events[1].v == 10,
                "lode: the rules note what happened: pegs mined, a keg gone up")
            fly(pr)
            check(pr.events[#pr.events].kind == "land" and pr.events[#pr.events].gain == 20 and near(pr.events[#pr.events].x, W / 2, 40) and pr.events[#pr.events].caught == false, "lode: and where each bomb landed")
            local one = Run.New(11)
            local op = peg(W / 2, 300)
            one.pegs = { op }
            one:Fire(0)
            while one.state == "flying" and op.hits < 2 do one:Tick(STEP) end
            local hits = 0
            for _, e in ipairs(one.events) do if e.kind == "hit" and e.ref == op then hits = hits + 1 end end
            check(hits == 1 and one.pegsHit == 1, "lode: bouncing on a peg already mined is a hit, not another peg")
            one:Fire(0)
            fly(one)
            one:Fire(0)
            check(#one.events == 0 and one.pegsHit == 0, "lode: each shot starts its notes afresh")
        end

        -- the guild's hiscores (0.16.9, Jake: "add a hiscore"): on the board before and after a run, and in the
        -- middle of one from the Hiscores button
        do
            local L = Lode.layout
            local store = Sync:Store("lodes")
            for id in pairs(store) do store[id] = nil end
            Sync.index = nil
            Lode.run = nil
            ns.db.games.lode = nil
            Lode:Refresh()
            check(o:IsShown() and o.scoreTitle:IsShown() and o.scoreTitle:GetText() == "Guild hiscores" and o.noScores:IsShown()
                and not o.scores[1]:IsShown() and #o.scores == L.SCORE_ROWS and not side.scoresBtn:IsEnabled(),
                "hiscores: before a run the board has the guild's, or says there are none yet")
            local now = ns.Now()
            local function score(who, depth, ore, class)
                return Sync:Apply(Sync.collections.lodes, { id = who .. ":" .. (class or "warrior"), rev = now, by = who, author = who, t = now,
                    class = class or "warrior", depth = depth, ore = ore })
            end
            local tabs = o.scoreTabs
            check(#tabs == #Lode.CLASSES and tabs[1]:IsShown() and tabs[1].label:GetText() == "Warrior" and tabs[4].label:GetText() == "Hunter"
                and tabs[1].selected == true and not tabs[2].selected and Lode:ScoreClass() == "warrior" and not tabs[1].red
                and o.noScores:GetText() == "No Warrior scores yet. Be the first.",
                "class boards: a tab a class over the list, the first one up before anything's been played")
            score("Raider03-Realm", 6, 4000)
            score("Raider04-Realm", 6, 5200)
            score("Raider05-Realm", 9, 100)
            local sc = o.scores
            check(sc[1]:IsShown() and sc[1].rank:GetText() == "1." and sc[1].name:GetText() == "Raider05" and sc[1].floor:GetText() == "floor 9"
                and sc[1].ore:GetText() == "100 ore" and sc[2].name:GetText() == "Raider04" and sc[2].ore:GetText() == "5,200 ore"
                and sc[3].name:GetText() == "Raider03" and not sc[4]:IsShown() and not o.noScores:IsShown() and not sc[1].mine:IsShown(),
                "hiscores: scores show as they arrive, deepest first, then most ore")
            local cls = ns.db.guild.players["Raider05-Realm"].class
            check(cls and sc[1].name.__textColor[1] == RAID_CLASS_COLORS[cls].r, "hiscores: names in their class colour")
            -- laid out under Start run, centred on the board, clear of the pockets
            local r1l, r1t, r1w, r1h = STUB.rect(sc[1])
            local _, r8t, _, r8h = STUB.rect(sc[#sc])
            local _, stt, _, sth = STUB.rect(o.start)
            local _, ttl = STUB.rect(o.scoreTitle)
            check(near(r1l + r1w / 2, bl + bw / 2) and r1w == L.SCORE_W and near(bt - r1t, L.SCORE_TOP) and ttl < stt - sth and ttl > r1t
                and r8t - r8h >= bt - bh + Lode.POCKET_H + 20, "hiscores: the list sits under Start run, centred, clear of the pockets")
            -- our own best goes on it as it's made, marked
            local me = Sync:Me()
            -- the tabs: laid out over the list, edge to edge with it, and each its own board
            local t1l, t1t, t1w, t1h = STUB.rect(tabs[1])
            local t2l = STUB.rect(tabs[2])
            local t4l, _, t4w = STUB.rect(tabs[4])
            check(near(t1l, r1l) and near(t4l + t4w, r1l + r1w) and near(t2l - (t1l + t1w), L.SCORE_TAB_GAP) and t1w == L.SCORE_TAB_W and t1h == L.SCORE_TAB_H
                and near((t1t - t1h) - r1t, 6) and ttl > t1t, "class boards: the tabs span the list, between its title and its first row")
            score("Raider06-Realm", 4, 700, "mage")
            check(sc[1].name:GetText() == "Raider05" and sc[3]:IsShown() and not sc[4]:IsShown(), "class boards: a Mage's score isn't on the Warriors' board")
            STUB.Script(tabs[2], "OnClick")
            check(Lode:ScoreClass() == "mage" and tabs[2].selected == true and not tabs[1].selected and sc[1].name:GetText() == "Raider06"
                and sc[1].floor:GetText() == "floor 4" and not sc[2]:IsShown() and not o.noScores:IsShown(), "class boards: its tab shows the Mages' board")
            STUB.Script(tabs[3], "OnClick")
            check(o.noScores:IsShown() and o.noScores:GetText() == "No Rogue scores yet. Be the first." and not sc[1]:IsShown(), "class boards: (and an empty one says whose)")
            STUB.Script(tabs[1], "OnClick")
            local wasBest = Lode:Finish({ cleared = 7, total = 3000, class = "warrior" })
            check(wasBest == true and Lode:Best("warrior").depth == 7, "hiscores: (a new best of ours)")
            check(store[me .. ":warrior"] ~= nil and store[me .. ":warrior"].depth == 7 and store[me .. ":warrior"].ore == 3000, "hiscores: a new best of ours is shared")
            Lode:Refresh()
            check(sc[2].name:GetText() == "Jake" and sc[2].rank:GetText() == "2." and sc[2].floor:GetText() == "floor 7" and sc[2].mine:IsShown()
                and not sc[1].mine:IsShown() and sc[3].name:GetText() == "Raider04", "hiscores: and shows in its place, marked as ours")
            -- further down than the list is long: ours takes the last row, with its real rank
            for i = 1, 9 do score(("Deep%02d-Realm"):format(i), 20 + i, 10) end
            check(sc[1].name:GetText() == "Deep09" and sc[7].rank:GetText() == "7." and sc[8].name:GetText() == "Jake" and sc[8].rank:GetText() == "11."
                and sc[8].mine:IsShown() and not sc[7].mine:IsShown(), "hiscores: off the bottom of the list, ours still shows, with its real place")
            -- in the middle of a run: the Hiscores button
            local bsl, bst, bsw, bsh = STUB.rect(side.scoresBtn)
            local nrl, nrt, nrw = STUB.rect(side.newRun)
            check(near(nrl - (bsl + bsw), 8) and near(bst, nrt) and bsw == nrw and near((bsl + nrl + nrw) / 2, sl + sw / 2)
                and near((bst - bsh) - (st - sh), 12) and not side.scoresBtn.red, "hiscores: a Hiscores button beside New run, centred at the card's foot")
            startRun(o)
            local hr = Lode.run
            check(hr and hr.state == "aim" and not o:IsShown() and side.scoresBtn:IsEnabled() and not side.scoresBtn.selected, "hiscores: (a run under way)")
            STUB.Script(side.scoresBtn, "OnClick")
            check(o:IsShown() and o.title:GetText() == "Hiscores" and o.start:IsShown() and o.start.label:GetText() == "Back" and sc[1]:IsShown()
                and not o.tiles[1]:IsShown() and side.scoresBtn.selected == true, "hiscores: the button shows them over the board")
            STUB.Script(Lode.catcher, "OnClick")
            STUB.Script(board, "OnClick")
            check(hr.state == "aim" and hr.bombs == Lode.BOMBS, "hiscores: no bombs drop while they're up")
            startRun(o)
            check(Lode.run == hr and not o:IsShown() and not side.scoresBtn.selected and hr.shots == 0, "hiscores: Back returns to the same run")
            STUB.Script(side.scoresBtn, "OnClick")
            STUB.Script(side.scoresBtn, "OnClick")
            check(not o:IsShown(), "hiscores: (the button again closes them too)")
            -- not while a bomb is in the air
            hr.quota = 1e9
            STUB.cursorX, STUB.cursorY = bl + W / 2 + 60, bt - 400
            STUB.Script(board, "OnClick")
            check(hr.state == "flying" and not side.scoresBtn:IsEnabled(), "hiscores: the button waits while a bomb is in the air")
            STUB.Script(side.scoresBtn, "OnClick")
            check(not o:IsShown() and Lode.showScores == nil, "hiscores: (and does nothing then)")
            for _ = 1, 3000 do
                if hr.state ~= "flying" then break end
                STUB.Script(board, "OnUpdate", 0.02)
            end
            -- a run ending shows them again, with ours
            hr.pegs = {}
            hr.bombs = 1
            hr.dirty = true
            STUB.Script(board, "OnUpdate", 0.016)
            STUB.Script(board, "OnClick")
            for _ = 1, 3000 do
                if hr.state ~= "flying" then break end
                STUB.Script(board, "OnUpdate", 0.02)
            end
            check(hr.state == "over" and o:IsShown() and o.scoreTitle:IsShown() and sc[8].name:GetText() == "Jake" and o.start.label:GetText() == "New run",
                "hiscores: and they're up again when the run ends")
            -- the board follows the class being played, and the card's foot says our best with it
            STUB.Script(tabs[4], "OnClick")
            Lode:NewRun(7, "mage")
            STUB.Script(side.scoresBtn, "OnClick")
            check(Lode.scoreClass == nil and Lode:ScoreClass() == "mage" and tabs[2].selected == true and sc[1].name:GetText() == "Raider06"
                and o.sub:GetText():find("Each class has its own board", 1, true) and side.best:GetText() == "No Mage best yet",
                "class boards: a run's board is its class's, and the card says there's no best with it yet")
            STUB.Script(side.scoresBtn, "OnClick")
            Lode:Finish({ cleared = 2, total = 640, class = "mage" })
            Lode:Refresh()
            check(side.best:GetText() == "Mage best: floor 2, 640 ore", "class boards: the card's best is the class's")
            Lode:NewRun(8, "warrior")
            check(side.best:GetText() == "Warrior best: floor 7, 3,000 ore" and not tabs[1]:IsShown(), "class boards: (each class its own; no tabs with the board away)")
            Lode.run = nil
            Lode:Refresh()
            check(Lode:ScoreClass() == "warrior" and side.best:GetText() == "Warrior best: floor 7, 3,000 ore" and tabs[1]:IsShown() and tabs[1].selected == true,
                "class boards: between runs it's the class last played")
            -- a run is kept through a logout or a disconnect (Jake: "people are losing runs to logging out or dcing")
            do
                local function kept() return Lode.Saved().run end
                Lode:NewRun(11, "rogue")
                local kr = Lode.run
                check(type(kept()) == "table" and kept().v == ns.VERSION and kept().run.class == "rogue" and kept().run.rand == nil and kept().run.pegs ~= kr.pegs,
                    "saved runs: a Poggle run is kept as it starts")
                kr.upgrades.rich, kr.total = 2, 555
                STUB.Script(board, "OnUpdate", 0.5)
                check(kept().run.total ~= 555, "saved runs: (not every frame)")
                STUB.Script(board, "OnUpdate", 0.6)
                check(kept().run.total == 555 and kept().run.upgrades.rich == 2 and Lode.KEEP_EVERY == 1, "saved runs: and again every second it's up")
                kr.total = 600
                local guild = ns.db.guild
                STUB.Fire("PLAYER_LOGOUT")
                ns.db.guild = guild
                check(kept().run.total == 600, "saved runs: and on the way out")
                check(Lode:Resume() == false and Lode.run == kr, "saved runs: (nothing to pick up with a run already up)")
                -- logged back in: the page is built with no run, and picks it up
                local n = 0
                for _, q in ipairs(kr.pegs) do if not q.gone then n = n + 1 end end
                Lode.run = nil
                Lode.message:SetText("")
                check(Lode.resumed == true, "saved runs: (the page looks for a kept run once, the first time it's drawn)")
                Lode.resumed = nil
                Lode:Refresh() -- (the page drawn for the first time after logging in)
                check(Lode.resumed == true and Lode.run ~= nil and Lode.run ~= kr and Lode.message:GetText() == "Picked up where you left off."
                    and Lode.run.total == 600 and not o:IsShown(), "saved runs: opening Poggle after logging in picks the run up")
                Lode.run = nil
                Lode:Refresh()
                check(Lode.run == nil and o:IsShown(), "saved runs: (only then: a run put away later stays away)")
                Lode.message:SetText("")
                check(Lode:Resume() == true and Lode.run ~= kr and getmetatable(Lode.run) == Lode.Run and Lode.run.class == "rogue" and Lode.run.total == 600
                    and Lode.run:Has("rich") == 2 and Lode.run:PegsLeft() == n and Lode.run.bombs == kr.bombs and Lode.run.state == "aim"
                    and Lode.message:GetText() == "Picked up where you left off.", "saved runs: back in game the run is picked up where it was")
                Lode:Refresh()
                check(not o:IsShown() and side.floor:GetText() == "1" and side.best:GetText() == "No Rogue best yet", "saved runs: and it's on the board, ready to aim")
                -- a turn of the run is kept at once: an upgrade picked
                local pr = Lode.run
                pr.state, pr.offers, pr.cleared = "choose", { Lode.Spells("rogue")[1][1], Lode.Spells("rogue")[2][1], Lode.Spells("rogue")[3][1] }, 1
                Lode:Refresh()
                STUB.Script(o.tiles[1], "OnClick")
                check(pr.state == "aim" and pr.floor == 2 and kept().run.floor == 2 and kept().run.upgrades[Lode.Spells("rogue")[1][1]] == 1, "saved runs: an upgrade picked is kept at once")
                -- one from another version isn't picked up: the rules may have moved
                kept().v = "0.0.1"
                Lode.run = nil
                check(Lode:Resume() == false and kept() == nil and Lode.run == nil, "saved runs: a run from another version of the addon is dropped")
                Lode.Saved().run = { v = ns.VERSION, run = { state = "aim" } }
                check(Lode:Resume() == false and kept() == nil, "saved runs: (and one that makes no sense)")
                -- a run that ends isn't kept
                Lode:NewRun(12, "mage")
                local er = Lode.run
                er.pegs = {}
                er.bombs = 1
                er.dirty = true
                STUB.Script(board, "OnUpdate", 0.016)
                check(kept() ~= nil, "saved runs: (a run under way)")
                STUB.Script(board, "OnClick")
                for _ = 1, 3000 do
                    if er.state ~= "flying" then break end
                    STUB.Script(board, "OnUpdate", 0.02)
                end
                check(er.state == "over" and kept() == nil, "saved runs: a run that's over isn't kept")
                Lode.run = nil
                check(Lode:Resume() == false, "saved runs: (so there's nothing to pick up)")
                -- the wipe takes a kept run with it
                Lode:NewRun(13, "mage")
                Lode.Saved().wipe = 0
                check(Lode.Saved().run == nil, "saved runs: (a wipe takes the kept run too)")
                Lode.run = nil
                Lode.Saved().bests.mage, Lode.Saved().bests.rogue = nil, nil
                Lode.Saved().class = "warrior"
                Lode:Refresh()
            end
            for id in pairs(store) do store[id] = nil end
            Sync.index = nil
            STUB.sent = {}
        end

        Lode.run = nil
        ns.db.games.lode = nil
        Lode:Refresh()
        STUB.cursorX, STUB.cursorY = 0, 0
        Games:SetMode("wowdle")
        ns.Editor:ShowTab("home")
    end
    Lode.CART_W, Lode.CAVE_IN = realCartW, realCaveIn
end

-- 0.16.9: level milestones: a pop-up at 20, 30, 40 and 50, a banner at 60 ---------------------------
do
    local M, T, Roster, Chat = ns.Milestone, ns.GroupToast, ns.Roster, ns.Chat
    local G = ns.db.guild
    local me = ns.Sync:Me()
    check(M.Crossed(19, 20) == 20 and M.Crossed(19, 21) == 20 and M.Crossed(20, 21) == nil and M.Crossed(29, 41) == 40
        and M.Crossed(59, 60) == 60 and M.Crossed(1, 60) == 60 and M.Crossed(60, 60) == nil and M.Crossed(38, 39) == nil,
        "milestone: 20, 30, 40, 50 and 60, the highest one passed")
    -- two guildies online, one offline
    local saved = {}
    for i, m in ipairs(STUB.guild) do saved[i] = { m, m.online, m.level } end
    local function member(name, online, level)
        for _, m in ipairs(STUB.guild) do
            if m.name == name then m.online, m.level = online, level return m end
        end
        local m = { name = name, rankIndex = 2, level = level, online = online, class = "MAGE" }
        table.insert(STUB.guild, m)
        return m
    end
    local a, b, off = member("Dinger-Realm", true, 39), member("Sixty-Realm", true, 59), member("Sleeper-Realm", false, 49)
    Roster:ScanGuild()
    T.notes = {}
    if T.frame then T.frame:Hide() end
    if M.frame then M.frame:Hide() end
    M.queue = {}
    if Chat.frame then Chat.frame:Hide() end
    check(ns.db.settings.levelToasts == true, "milestone: on by default")

    -- someone reaches 40 while we watch: the small pop-up, with the game's level-up sound
    STUB.sounds = {}
    a.level = 40
    Roster:ScanGuild()
    local f = T.frame
    check(f and f:IsShown() and f.note and f.text:GetText():find("Dinger", 1, true) and f.text:GetText():find("reached level 40!", 1, true)
        and f.sub:GetText() == "Click to say congrats in guild chat" and f.icon:GetTexture() == ns.Profiles:Portrait("Dinger-Realm") and #STUB.sounds == 0
        and not (M.frame and M.frame:IsShown()), "milestone: a guildie reaching 40 pops up, without a sound (the game's level-up sound read as our own, Jake)")
    check(G.feed[1].kind == "level" and G.feed[1].name == "Dinger-Realm" and G.feed[1].value == 40, "milestone: (Activity still has it)")
    -- 0.20.0 (Jake): clicking a level-up whispers them our congrats. The first time it asks what to say, with "gz" typed in.
    do
        local Home, UI = ns.Home, ns.UI
        local said0 = #STUB.said
        ns.db.settings.grats = nil
        Home.gratsed = {}
        check(Home:GratsMessage() == nil and Home:GratsHint("Dinger-Realm", 40) == "Click to send congrats" and Home.GRATS_DEFAULT == "gz", "grats: no message until one is set")
        STUB.Script(f, "OnClick", "LeftButton")
        local pr = UI.promptFrame
        check(pr and pr:IsShown() and pr.box:GetText() == "gz" and pr.label:GetText():find("congrats message", 1, true) and ns.db.settings.grats == nil
            and not f:IsShown() and #STUB.said == said0 and not Home:Gratsed("Dinger-Realm", 40), "grats: the first click asks for a message, with gz typed in, and sends nothing yet")
        STUB.Script(pr.box, "OnEnterPressed")
        local last = STUB.said[#STUB.said]
        -- (from the pop-up it goes to guild chat: Jake, "let's make the grats feature on popups go to guild chat")
        check(ns.db.settings.grats == "gz" and #STUB.said == said0 + 1 and last.text == "gz" and last.type == "GUILD" and last.target == nil
            and Home:Gratsed("Dinger-Realm", 40) and not pr:IsShown(), "grats: Enter keeps it and says it in guild chat")
        check(STUB.printed[#STUB.printed]:find("said in guild chat", 1, true) and Home:GratsHint("Dinger-Realm", 41, true) == "Click to say in guild chat: gz"
            and Home:GratsHint("Dinger-Realm", 40, true) == "Congrats sent", "grats: (and the pop-up's hint says where it goes)")
        STUB.printed = {}
        check(Home:Grats("Dinger-Realm", 40) == false and #STUB.said == said0 + 1 and STUB.printed[1]:find("already congratulated Dinger", 1, true)
            and Home:GratsHint("Dinger-Realm", 40) == "Congrats sent", "grats: once for a level-up")
        check(Home:GratsHint("Dinger-Realm", 41) == "Click to send: gz", "grats: (the next level is a new one, and the hint says what will go)")
        -- the Activity line: hover says so, a click sends
        ns.Editor:ShowTab("home")
        Home.feedCard.offset = 0
        Home:Refresh()
        local row = Home.feedCard.rows[1]
        check(row.item.kind == "level" and row.item.name == "Dinger-Realm", "grats: (the level-up is Activity's top line)")
        row.item.value = 41
        STUB.Script(row, "OnEnter")
        local hinted = false
        for _, line in ipairs(GameTooltip.lines) do if line == "Click to send: gz" then hinted = true end end
        check(GameTooltip.shown and hinted, "grats: hovering a level-up in Activity says a click sends your message")
        STUB.Script(row, "OnLeave")
        STUB.Script(row, "OnClick", "LeftButton")
        check(#STUB.said == said0 + 2 and STUB.said[#STUB.said].text == "gz" and STUB.said[#STUB.said].type == "WHISPER" and STUB.said[#STUB.said].target:find("Dinger", 1, true)
            and Home:Gratsed("Dinger-Realm", 41) and not pr:IsShown(), "grats: clicking it whispers them at once, now there's a message")
        row.item.value = 40
        -- only a level-up, only someone else, only someone online
        local n = #STUB.said
        Home.gratsed = {}
        STUB.printed = {}
        check(Home:Grats(me, 40) == false and Home:Grats(nil, 40) == false and Home:GratsHint(me, 40) == nil and #STUB.printed == 0, "grats: not to yourself")
        local wasOn = Roster.online["Dinger-Realm"]
        Roster.online["Dinger-Realm"] = nil
        check(Home:Grats("Dinger-Realm", 40) == false and Home:GratsHint("Dinger-Realm", 40) == nil and STUB.printed[1]:find("Dinger is offline", 1, true) and #STUB.said == n,
            "grats: not to someone offline")
        Roster.online["Dinger-Realm"] = wasOn
        local join = { t = ns.Now(), kind = "join", name = "Dinger-Realm" }
        local keep = row.item
        row.item = join
        STUB.Script(row, "OnClick", "LeftButton")
        check(#STUB.said == n, "grats: (a line that isn't a level-up does nothing)")
        row.item = keep
        -- when whispers can't go
        local realRestricted = ns.Comm.IsRestricted
        ns.Comm.IsRestricted = function() return true end
        check(Home:Grats("Dinger-Realm", 40) == false and #STUB.said == n and not Home:Gratsed("Dinger-Realm", 40), "grats: nothing is marked sent when whispers are locked")
        STUB.printed = {}
        check(Home:Grats("Dinger-Realm", 40, nil, nil, nil, true) == false and #STUB.said == n and STUB.printed[1]:find("guild chat can't be sent", 1, true), "grats: (nor to guild chat)")
        ns.Comm.IsRestricted = realRestricted
        -- the pop-up's click with a message already set: straight to guild chat
        check(Home:Grats("Dinger-Realm", 40, nil, nil, nil, true) == true and #STUB.said == n + 1 and STUB.said[#STUB.said].type == "GUILD"
            and STUB.said[#STUB.said].target == nil and Home:Gratsed("Dinger-Realm", 40), "grats: with a message set the pop-up says it in guild chat at once")
        Home.gratsed = {}
        n = #STUB.said
        -- the message: trimmed, never empty, not endless, and a bare | is doubled on the way out
        check(Home:SetGrats("   ") == false and Home:SetGrats("") == false and Home:SetGrats(nil) == false and ns.db.settings.grats == "gz", "grats: an empty message isn't kept")
        check(Home:SetGrats("  grats!  ") == true and Home:GratsMessage() == "grats!", "grats: it's trimmed")
        check(Home:SetGrats(("x"):rep(200)) and #Home:GratsMessage() == Home.GRATS_MAX, "grats: and no longer than a line")
        Home:SetGrats("gz | nice")
        check(Home:Grats("Dinger-Realm", 40) == true and STUB.said[#STUB.said].text == "gz || nice", "grats: a | is sent doubled (a bare one is refused by the game)")
        ns.db.settings.grats = 5
        check(Home:GratsMessage() == nil, "grats: (a broken setting counts as none)")
        -- the Congrats button on Activity: look at it, change it
        ns.db.settings.grats = "gz"
        local btn = Home.feedCard.grats
        local bl, bt, bw = STUB.rect(btn)
        local cl, ct, cw = STUB.rect(Home.feedCard)
        check(btn:IsShown() and btn.label:GetText() == "Congrats" and bl + bw <= cl + cw and bl > cl + cw / 2 and bt <= ct, "grats: a Congrats button sits in Activity's head")
        STUB.Script(btn, "OnEnter")
        check(GameTooltip.shown and GameTooltip.lines[1] == "Your congrats message" and GameTooltip.lines[2] == "gz", "grats: hovering it shows your message")
        STUB.Script(btn, "OnLeave")
        n = #STUB.said
        STUB.Script(btn, "OnClick")
        check(pr:IsShown() and pr.box:GetText() == "gz", "grats: clicking it opens the box with your message in it")
        pr.box:SetText("Grats on the ding!")
        STUB.Script(pr.box, "OnEnterPressed")
        check(ns.db.settings.grats == "Grats on the ding!" and #STUB.said == n and not pr:IsShown(), "grats: Enter changes it (and whispers nobody)")
        STUB.Script(btn, "OnClick")
        pr.box:SetText("something else")
        STUB.Script(pr.box, "OnEscapePressed")
        check(ns.db.settings.grats == "Grats on the ding!" and not pr:IsShown(), "grats: Escape leaves it as it was")
        STUB.Script(btn, "OnClick")
        pr.box:SetText("  ")
        STUB.Script(pr.box, "OnEnterPressed")
        check(ns.db.settings.grats == "Grats on the ding!", "grats: (an empty box doesn't wipe it)")
        ns.db.settings.grats = nil
        STUB.Script(btn, "OnEnter")
        check(GameTooltip.lines[2]:find("Not set yet", 1, true), "grats: (unset, it says so)")
        STUB.Script(btn, "OnLeave")
        Home.gratsed = {}
        ns.Editor:ShowTab("games")
        -- (the whisper may have opened a chat with them)
        local made = Chat:Store()[Chat.Key({ me, "Dinger-Realm" })]
        if made then Chat:Delete(made) end
    end
    Chat.frame:Hide()
    -- an ordinary level is just Activity
    a.level = 41
    Roster:ScanGuild()
    check(not f:IsShown() and #T.notes == 0 and G.feed[1].value == 41, "milestone: an ordinary level-up is no pop-up")
    -- two levels at once, across 50
    a.level = 51
    Roster:ScanGuild()
    check(f:IsShown() and f.text:GetText():find("reached level 50!", 1, true), "milestone: passing 50 in one go still counts")
    f:Hide()
    -- not for someone offline (it happened earlier), nor what's found at login
    off.level = 50
    Roster:ScanGuild()
    check(not f:IsShown() and #T.notes == 0, "milestone: not for an offline member's level")
    a.level = 60
    Roster.sessionScan = nil
    Roster:ScanGuild()
    check(not f:IsShown() and not (M.frame and M.frame:IsShown()) and #M.queue == 0, "milestone: not for what's found at login")
    -- turned off in Settings
    ns.db.settings.levelToasts = false
    b.level = 60
    Roster:ScanGuild()
    check(not (M.frame and M.frame:IsShown()) and #M.queue == 0 and not f:IsShown(), "milestone: none with Level-up pop-ups off")
    ns.db.settings.levelToasts = true

    -- 60: the banner
    G.players["Sixty-Realm"].level = 59
    STUB.sounds = {}
    Roster:ScanGuild()
    local bn = M.frame
    check(bn and bn:IsShown() and not f:IsShown() and bn.level:GetText() == "LEVEL 60" and bn.who:GetText() == "Sixty"
        and bn.who.__textColor[1] == RAID_CLASS_COLORS.MAGE.r and bn.sub:GetText() == "One of <Pog Squad> has made it."
        and bn.portrait:GetTexture() == ns.Profiles:Portrait("Sixty-Realm") and bn.level.__fontSize >= 30,
        "milestone: reaching 60 gets a banner with their name, in their class colour")
    local quest = false
    for _, id in ipairs(STUB.sounds) do if id == SOUNDKIT.IG_QUEST_LIST_COMPLETE then quest = true end end
    local levelUp = false
    for _, id in ipairs(STUB.sounds) do if id == 888 or (SOUNDKIT.LEVELUP and id == SOUNDKIT.LEVELUP) then levelUp = true end end
    check(quest and not levelUp and bn:GetAlpha() == 0 and bn.__strata == "DIALOG", "milestone: with a chime of its own (not the level-up sound), arriving from nothing")
    STUB.Script(bn, "OnUpdate", M.IN / 2)
    local midAlpha, midScale, midLine = bn:GetAlpha(), bn:GetScale(), bn.lines[1]:GetWidth()
    STUB.Script(bn, "OnUpdate", M.IN / 2 + 0.01)
    check(midAlpha > 0 and midAlpha < 1 and midScale > 1 and midLine > 1 and midLine < 380 and bn:GetAlpha() == 1 and near(bn:GetScale(), 1)
        and near(bn.lines[1]:GetWidth(), 380) and near(bn.lines[2]:GetWidth(), 380), "milestone: it lands a little large and settles, its rules opening out")
    local bl, bt, bw, bh = STUB.rect(bn)
    local inside, lit = true, 0
    for _, sp in ipairs(bn.sparks) do
        local l, t, w = STUB.rect(sp)
        if l + w / 2 < bl or l + w / 2 > bl + bw or t > bt + 4 or t < bt - bh - 4 then inside = false end
        if sp:GetAlpha() > 0.05 then lit = lit + 1 end
    end
    check(#bn.sparks == M.SPARKS and inside and lit > 4, "milestone: gold sparks drift up through it")
    local s1 = STUB.rect(bn.sparks[1])
    local _, s1t = STUB.rect(bn.sparks[1])
    STUB.Script(bn, "OnUpdate", 0.5)
    local _, s1t2 = STUB.rect(bn.sparks[1])
    check(s1t2 ~= s1t and bn:IsShown() and bn:GetAlpha() == 1, "milestone: (they move, and it stays a while)")
    STUB.Script(bn, "OnUpdate", M.HOLD)
    check(bn:IsShown() and bn:GetAlpha() < 1 and bn:GetAlpha() > 0, "milestone: then it fades")
    STUB.Script(bn, "OnUpdate", M.OUT)
    check(not bn:IsShown(), "milestone: and goes")

    -- two at once take turns; a click sends one on its way; none in a fight
    M:Celebrate("Dinger-Realm", 60)
    M:Celebrate("Sixty-Realm", 60)
    check(bn:IsShown() and bn.who:GetText() == "Dinger" and #M.queue == 1, "milestone: two banners take turns")
    STUB.Script(bn, "OnClick", "LeftButton")
    check(bn:IsShown() and bn.who:GetText() == "Sixty" and #M.queue == 0 and bn:GetAlpha() == 0, "milestone: a click dismisses one, and the next arrives")
    STUB.Script(bn, "OnClick", "RightButton")
    check(not bn:IsShown(), "milestone: (and that one)")
    STUB.combat = true
    M:Celebrate("Sixty-Realm", 60)
    check(bn:IsShown() and #M.queue == 0 and bn.who:GetText() == "Sixty", "milestone: a banner shows in a fight too")
    STUB.combat = false
    bn:Hide()

    -- our own: "You"
    M:Celebrate(me, 60)
    check(bn.who:GetText() == "You" and bn.sub:GetText() == "The long road ends. Well played.", "milestone: our own 60 says You")
    bn:Hide()
    T.notes = {}
    f:Hide()
    M:Celebrate(me, 20)
    check(f:IsShown() and f.text:GetText() == "You reached level 20!" and f.sub:GetText() == "" and f.note.onClick == nil, "milestone: and our own 20, with nothing to click")
    f:Hide()

    -- with Pop-up sounds off in Settings they're silent
    ns.db.settings.sounds = false
    STUB.sounds = {}
    M:Celebrate(me, 30)
    M:Celebrate(me, 60)
    check(#STUB.sounds == 0 and f:IsShown() and bn:IsShown(), "milestone: silent with Pop-up sounds off")
    ns.db.settings.sounds = true
    f:Hide()
    bn:Hide()
    T.notes = {}

    -- /pog ding: a look at them
    SlashCmdList.POGRAID("ding")
    check(bn:IsShown() and bn.level:GetText() == "LEVEL 60" and bn.who:GetText() == "You", "milestone: /pog ding previews the banner")
    bn:Hide()
    SlashCmdList.POGRAID("ding 40")
    check(f:IsShown() and f.text:GetText() == "You reached level 40!" and not bn:IsShown(), "milestone: /pog ding 40 previews the small one")
    f:Hide()

    -- tidy up
    T.notes, M.queue = {}, {}
    for _, e in ipairs(saved) do e[1].online, e[1].level = e[2], e[3] end
    for i = #STUB.guild, #saved + 1, -1 do table.remove(STUB.guild, i) end
    Roster:ScanGuild()
    for _, n in ipairs({ "Dinger-Realm", "Sixty-Realm", "Sleeper-Realm" }) do G.players[n] = nil end
    for i = #G.feed, 1, -1 do
        local n = G.feed[i].name
        if n == "Dinger-Realm" or n == "Sixty-Realm" or n == "Sleeper-Realm" then table.remove(G.feed, i) end
    end
    ns.Attendance.keyCache = nil
    STUB.sounds = {}
    ns.Editor:ShowTab("home")
end

-- 0.16.9: Games open by themselves on a flight path, if asked ---------------------------------------
do
    local Games, E = ns.Games, ns.Editor
    E:ShowTab("home")
    E.frame:Hide()
    STUB.timers = {}
    STUB.onTaxi = true
    STUB.Fire("PLAYER_CONTROL_LOST")
    STUB.Advance(Games.FLIGHT_WAIT + 0.5)
    check(ns.db.settings.gamesOnFlight == false and not E.frame:IsShown(), "flight: nothing opens unless it's been asked for")
    ns.db.settings.gamesOnFlight = true
    STUB.Fire("PLAYER_CONTROL_LOST")
    STUB.Advance(Games.FLIGHT_WAIT - 0.2)
    check(not E.frame:IsShown() and Games.FLIGHT_WAIT >= 0.5, "flight: (not at once: the game says we're flying a moment later)")
    STUB.Advance(0.3)
    check(E.frame:IsShown() and E.currentTab == "games" and Games.page:IsVisible(), "flight: taking a flight path opens Games")
    -- losing control for another reason isn't a flight
    E.frame:Hide()
    STUB.onTaxi = false
    STUB.Fire("PLAYER_CONTROL_LOST")
    STUB.Advance(Games.FLIGHT_WAIT + 0.1)
    check(not E.frame:IsShown(), "flight: losing control for any other reason doesn't")
    -- a window that's already open is left on its tab
    STUB.onTaxi = true
    E:Toggle("home")
    STUB.Fire("PLAYER_CONTROL_LOST")
    STUB.Advance(Games.FLIGHT_WAIT + 0.1)
    check(E.frame:IsShown() and E.currentTab == "home", "flight: a window already open is left as it is")
    -- unticked while we wait: nothing
    E.frame:Hide()
    STUB.Fire("PLAYER_CONTROL_LOST")
    ns.db.settings.gamesOnFlight = false
    STUB.Advance(Games.FLIGHT_WAIT + 0.1)
    check(not E.frame:IsShown(), "flight: unticking it in the meantime stops it")
    -- the checkbox in Settings
    E:ShowTab("settings")
    local c = ns.Settings.checks[10]
    STUB.Script(c, "OnClick")
    check(ns.db.settings.gamesOnFlight == true and c.checked, "flight: ticked in Settings")
    STUB.Script(c, "OnClick")
    check(ns.db.settings.gamesOnFlight == false and not c.checked, "flight: and unticked")
    STUB.onTaxi = nil
    E:ShowTab("home")
end

-- 0.16.10: the guild roster is asked for in the background, so level-ups are noticed with the window closed ---
do
    local Roster, M, T = ns.Roster, ns.Milestone, ns.GroupToast
    local G = ns.db.guild
    ns.Editor:ShowTab("home")
    ns.Editor.frame:Hide()
    STUB.timers = {}
    STUB.guildRequests = 0
    STUB.Fire("PLAYER_LOGIN")
    STUB.Advance(5)
    local atLogin = STUB.guildRequests
    STUB.Advance(Roster.POLL - 1)
    check(atLogin >= 1 and STUB.guildRequests == atLogin, "roster: asked for at login, then not again straight away")
    STUB.Advance(1)
    check(STUB.guildRequests == atLogin + 1, "roster: asked for again half a minute later, with the window closed")
    for _ = 1, 3 do STUB.Advance(Roster.POLL) end -- (the stub jumps the clock in one go: a step at a time)
    check(STUB.guildRequests == atLogin + 4 and Roster.POLL >= 15 and Roster.POLL <= 60, "roster: and every half minute after")
    -- not in a fight, and not without a guild; it picks up again after
    STUB.combat = true
    for _ = 1, 2 do STUB.Advance(Roster.POLL) end
    check(STUB.guildRequests == atLogin + 4, "roster: not asked for in a fight")
    STUB.combat = false
    local savedGuild = STUB.guild
    STUB.guild = nil
    STUB.Advance(Roster.POLL)
    check(STUB.guildRequests == atLogin + 4, "roster: nor without a guild")
    STUB.guild = savedGuild
    STUB.Advance(Roster.POLL)
    check(STUB.guildRequests == atLogin + 5, "roster: it carries on afterwards")
    -- so a level-up while the window is closed pops up when the game answers
    local saved = {}
    for i, m in ipairs(STUB.guild) do saved[i] = { m, m.online, m.level } end
    local m = { name = "Thirty-Realm", rankIndex = 2, level = 29, online = true, class = "MAGE" }
    table.insert(STUB.guild, m)
    Roster:ScanGuild()
    T.notes = {}
    if T.frame then T.frame:Hide() end
    m.level = 30
    STUB.Advance(Roster.POLL)
    STUB.Fire("GUILD_ROSTER_UPDATE") -- (the game's answer to the ask)
    check(not ns.Editor.frame:IsShown() and T.frame:IsShown() and T.frame.text:GetText():find("Thirty", 1, true)
        and T.frame.text:GetText():find("level 30!", 1, true), "milestone: a level-up pops up with the window closed")
    T.frame:Hide()
    T.notes = {}
    for _, e in ipairs(saved) do e[1].online, e[1].level = e[2], e[3] end
    for i = #STUB.guild, #saved + 1, -1 do table.remove(STUB.guild, i) end
    Roster:ScanGuild()
    G.players["Thirty-Realm"] = nil
    for i = #G.feed, 1, -1 do
        if G.feed[i].name == "Thirty-Realm" then table.remove(G.feed, i) end
    end
    ns.Attendance.keyCache = nil
    STUB.timers = {}
    ns.Editor:ShowTab("home")
end

-- 0.17.0: Siegebreaker, the brick-breaker roguelike (Siege.lua) ---------------------------------------
do
    local Siege, Sync = ns.Siege, ns.Sync
    local Run = Siege.Run
    local W, H, STEP = Siege.W, Siege.H, Siege.STEP
    local BW, BH, GX, GY = Siege.BRICK_W, Siege.BRICK_H, Siege.GRID_X, Siege.GRID_Y
    local function count(t) local n = 0 for _ in pairs(t or {}) do n = n + 1 end return n end
    -- a run on a wall of our own: rows of 13 characters
    local function wall(...)
        local saved = Siege.LEVELS[1]
        Siege.LEVELS[1] = { name = "Test", rows = { ... } }
        local run = Run.New(7)
        run.stage = 0
        run:NextStage(1)
        Siege.LEVELS[1] = saved
        return run
    end
    local function ball(run, x, y, vx, vy)
        run.balls = { { x = x, y = y, vx = vx, vy = vy } }
        run.state = "play"
        return run.balls[1]
    end
    local function ticks(run, n) for _ = 1, n do if run.state ~= "play" then break end run:Tick(STEP) end end
    local function speedOf(b) return math.sqrt(b.vx * b.vx + b.vy * b.vy) end
    local function kinds(run)
        local k = {}
        for _, e in ipairs(run.events) do k[e.kind] = (k[e.kind] or 0) + 1 end
        return k
    end

    -- the fifty walls: ten tiers of five, each well formed, each brick reachable without going through steel
    do
        local names, shapes, ok, why = {}, {}, true, ""
        for i, lv in ipairs(Siege.LEVELS) do
            local key = table.concat(lv.rows, "/")
            if names[lv.name] or shapes[key] then ok, why = false, why .. " twice:" .. lv.name end
            names[lv.name], shapes[key] = true, true
            if #lv.rows > Siege.ROWS or #lv.rows < 3 then ok, why = false, why .. " rows:" .. lv.name end
            local cell, breakable = {}, 0
            for r = 1, Siege.ROWS + 1 do cell[r] = {} end
            for r, row in ipairs(lv.rows) do
                if #row ~= Siege.COLS then ok, why = false, why .. " width:" .. lv.name end
                for c = 1, #row do
                    local ch = row:sub(c, c)
                    if ch ~= "." then
                        local k = Siege.Brick(ch)
                        if not k then ok, why = false, why .. " char:" .. lv.name else
                            cell[r][c] = k.steel and "#" or "b"
                            if not k.steel then breakable = breakable + 1 end
                        end
                    end
                end
            end
            if breakable < 12 then ok, why = false, why .. " few:" .. lv.name end
            local seen, stack, reached = {}, {}, 0
            for c = 1, Siege.COLS do stack[#stack + 1] = { c, Siege.ROWS + 1 } end
            while #stack > 0 do
                local at = table.remove(stack)
                local c, r = at[1], at[2]
                if c >= 1 and c <= Siege.COLS and r >= 1 and r <= Siege.ROWS + 1 and not seen[r * 100 + c] and cell[r][c] ~= "#" then
                    seen[r * 100 + c] = true
                    if cell[r][c] == "b" then reached = reached + 1 end
                    stack[#stack + 1] = { c + 1, r }
                    stack[#stack + 1] = { c - 1, r }
                    stack[#stack + 1] = { c, r + 1 }
                    stack[#stack + 1] = { c, r - 1 }
                end
            end
            if reached ~= breakable then ok, why = false, why .. " walled in:" .. lv.name end
        end
        check(#Siege.LEVELS == 50 and Siege.TIERS * Siege.PER_TIER == 50, "siege: fifty walls, ten tiers of five")
        check(ok, "siege: every wall has its own name and shape, fits the grid, and every brick can be reached" .. why)
        check(Siege.LEVELS[1].name == "First Wall" and Siege.LEVELS[50].name == "The Throne", "siege: from the First Wall to The Throne")
    end

    -- what a wall is made of
    do
        local a, two, stone, steel, powder, gold = Siege.Brick("r"), Siege.Brick("R"), Siege.Brick("%"), Siege.Brick("#"), Siege.Brick("*"), Siege.Brick("$")
        check(a.hp == 1 and two.hp == 2 and two.max == 2 and two.color == a.color and stone.hp == 3 and steel.steel and powder.boom and gold.gold
            and Siege.Brick(".") == nil and Siege.Brick("?") == nil, "siege: bricks of one, two and three hits, steel, powder and gold")
        local bricks, grid, left = Siege.Wall(1)
        check(#bricks == 39 and left == 39 and grid[1][1] == bricks[1] and bricks[1].x == GX and bricks[1].y == GY and grid[3][13].x == GX + 12 * BW
            and grid[3][13].y == GY + 2 * BH and grid[4][1] == nil, "siege: a wall is its bricks, each in its place on the board")
    end

    -- a run: wall 1 from the first tier, three lives, a ball waiting on the paddle
    local run = Run.New(11)
    check(run.stage == 1 and run.level >= 1 and run.level <= 5 and run.name == Siege.LEVELS[run.level].name and run.lives == 3 and run.score == 0
        and run.state == "serve" and #run.balls == 1 and run.balls[1].stuck == 0 and run.balls[1].x == run.paddleX
        and run.balls[1].y == Siege.PADDLE_Y - Siege.BALL_R and run.speed == Siege.SPEED and run:PaddleW() == Siege.PADDLE_W,
        "siege: a run starts on a first-tier wall with three lives and a ball on the paddle")
    do
        local tiers, far = true, true
        local seen = {}
        for seed = 1, 300 do
            local r = Run.New(seed)
            for stage = 1, 14 do
                local level = r:PickLevel(stage)
                seen[level] = true
                if stage <= 10 and (level < (stage - 1) * 5 + 1 or level > stage * 5) then tiers = false end
                if stage > 10 and (level < 26 or level > 50) then far = false end
            end
        end
        check(tiers and far and count(seen) == 50, "siege: each stage draws a wall from its tier (the harder half after the tenth), and all fifty turn up")
    end

    -- the paddle goes where the mouse is, inside the walls, and a waiting ball rides it
    run:Step(0.016, 100)
    check(run.paddleX == 100 and run.balls[1].x == 100, "siege: the paddle follows the mouse, a waiting ball with it")
    run:Step(0.016, -500)
    local half = run:PaddleW() / 2
    check(run.paddleX == half and run.balls[1].x == half, "siege: not past the left wall")
    run:Step(0.016, 9999)
    check(run.paddleX == W - half and run.state == "serve", "siege: nor the right; nothing moves until it's fired")
    run:Step(0.016, W / 2)
    -- click: off it goes, upward, at the stage's speed, a little to one side
    check(run:Launch() == true and run.state == "play" and run.balls[1].stuck == nil and run.balls[1].vy < 0 and run.balls[1].vx ~= 0
        and near(speedOf(run.balls[1]), run.speed, 1e-6) and run:Launch() == false, "siege: a click fires the ball up off the paddle")

    -- walls and the ceiling turn a ball back
    do
        local r = wall(".............", "......r......")
        local b = ball(r, 12, 400, -200, -100)
        ticks(r, 30)
        check(b.vx > 0 and b.x >= Siege.BALL_R, "siege: the left wall turns a ball back")
        b = ball(r, W - 12, 400, 200, -100)
        ticks(r, 30)
        check(b.vx < 0 and b.x <= W - Siege.BALL_R, "siege: and the right")
        b = ball(r, 300, 10, 50, -250)
        ticks(r, 30)
        check(b.vy > 0 and b.y >= Siege.BALL_R, "siege: and the ceiling")
    end

    -- a brick: hit from below it breaks, the ball comes back down, ten points
    do
        local r = wall(".............", ".............", "......r.....y")
        local k = r.grid[3][7]
        local b = ball(r, k.x + BW / 2, k.y + BH + 30, 0, -300)
        ticks(r, 60)
        check(k.gone and r.grid[3][7] == nil and b.vy > 0 and r.score == 10 and r.left == 1 and kinds(r)["break"] == 1 and r.state == "play",
            "siege: a ball breaks a brick and bounces off it")
        -- from the side it goes back the way it came
        local y = r.grid[3][13]
        b = ball(r, y.x - 30, y.y + BH / 2, 300, 0.001)
        r.left = 5 -- (so breaking it doesn't end the wall)
        ticks(r, 60)
        check(y.gone and b.vx < 0, "siege: hit from the side, the ball goes back sideways")
    end
    -- two hits, three hits, and Heavy Shot
    do
        local r = wall(".............", "......R.....%", "y............")
        local k = r.grid[2][7]
        local b = ball(r, k.x + BW / 2, k.y + BH + 20, 0, -300)
        ticks(r, 40)
        check(not k.gone and k.hp == 1 and kinds(r).hit == 1 and r.score == 0 and b.vy > 0, "siege: a framed brick takes the first hit")
        b = ball(r, k.x + BW / 2, k.y + BH + 20, 0, -300)
        ticks(r, 40)
        check(k.gone and r.score == 20, "siege: and breaks on the second, for twice the points")
        local st = r.grid[2][13]
        for _ = 1, 3 do
            b = ball(r, st.x + BW / 2, st.y + BH + 20, 0, -300)
            ticks(r, 40)
        end
        check(st.gone and r.score == 50, "siege: stone takes three")
        local h = wall(".............", "......R......", "y............")
        h.upgrades.power = 1
        ball(h, h.grid[2][7].x + BW / 2, h.grid[2][7].y + BH + 20, 0, -300)
        ticks(h, 40)
        check(h.left == 1 and h.score == 20, "siege: Heavy Shot breaks a framed brick in one")
    end
    -- steel never breaks, and doesn't have to
    do
        local r = wall(".............", "......#......", "y............")
        local k = r.grid[2][7]
        local b = ball(r, k.x + BW / 2, k.y + BH + 20, 0, -300)
        ticks(r, 40)
        check(not k.gone and r.left == 1 and b.vy > 0 and kinds(r).clank == 1 and near(speedOf(b), 300, 1e-6), "siege: steel turns the ball and stays")
        local last = r.grid[3][1]
        r:Destroy(last)
        r:Tick(STEP)
        check(r.state == "choose" and not k.gone, "siege: the wall is down when everything but the steel is")
    end
    -- powder takes its neighbours with it, and the next powder along; steel stands
    do
        local r = wall("rrr#r........", "r**rr........", "rrrrr........", "............y")
        local steel = r.grid[1][4]
        r:Destroy(r.grid[2][2])
        local gone = 0
        for _, k in ipairs(r.bricks) do if k.gone then gone = gone + 1 end end
        check(gone == 11 and not steel.gone and r.grid[1][4] == steel and r.left == 4 and kinds(r).boom == 2 and r.score == 110,
            "siege: powder blows up the bricks round it, other powder in turn, never steel")
        local wide = wall("rrrrr", "rrrrr", "rr*rr", "rrrrr", "rrrrr", "............y")
        wide.upgrades.blast = 1
        wide:Destroy(wide.grid[3][3])
        check(wide.left == 1, "siege: Bigger Booms reaches two bricks out")
        local small = wall("rrrrr", "rrrrr", "rr*rr", "rrrrr", "rrrrr", "............y")
        small:Destroy(small.grid[3][3])
        check(small.left == 17, "siege: (one, without it)")
    end
    -- gold, and War Chest
    do
        local r = wall("$r...........", "y............")
        r:Destroy(r.grid[1][1])
        check(r.score == 50, "siege: gold is worth five bricks")
        r.upgrades.gold = 2
        r:Destroy(r.grid[1][2])
        check(r.score == 50 + 20, "siege: War Chest adds half again, each")
    end

    -- the paddle: where the ball lands sets the angle it leaves at, and each hit quickens it a little
    do
        local r = wall("y............")
        r.paddleX = 280
        local hw = r:PaddleW() / 2
        local b = ball(r, 280 + hw * 0.5, Siege.PADDLE_Y - 20, 0, 300)
        ticks(r, 40)
        check(b.vy < 0 and b.vx > 0 and near(math.atan2(b.vx, -b.vy), 0.5 * Siege.MAX_ANGLE, 0.02) and r.pace > 1
            and near(speedOf(b), r.speed * r.pace, 1e-6), "siege: off the right half of the paddle the ball goes right, a little faster")
        b = ball(r, 280 - hw, Siege.PADDLE_Y - 20, 0, 300)
        ticks(r, 40)
        check(b.vx < 0 and near(math.atan2(-b.vx, -b.vy), Siege.MAX_ANGLE, 0.02), "siege: off the left end, hard left")
        b = ball(r, 280, Siege.PADDLE_Y - 20, 0, 300)
        ticks(r, 40)
        check(b.vy < 0 and math.abs(b.vx) > 20, "siege: dead centre still goes a little to one side (never straight up and down for ever)")
        r.pace = Siege.MAX_PACE
        b = ball(r, 300, Siege.PADDLE_Y - 20, 0, 300)
        ticks(r, 40)
        check(r.pace == Siege.MAX_PACE and near(speedOf(b), r.speed * Siege.MAX_PACE, 1e-6), "siege: the pace tops out")
        -- a ball that would go nearly flat is given some rise
        local flat = { vx = 300, vy = 1 }
        r:Steady(flat)
        check(math.abs(flat.vy) >= Siege.MIN_RISE * 300 - 1e-6 and near(speedOf(flat), math.sqrt(300 * 300 + 1), 1e-6), "siege: a ball always keeps some up-and-down")
    end

    -- missing the ball costs a life; the last one ends the run
    do
        local r = wall("y............")
        r.paddleX = 100
        r.pace = 1.3 -- (it had been speeding up)
        ball(r, 400, H - 30, 0, 300)
        ticks(r, 200)
        check(r.lives == 2 and r.state == "serve" and #r.balls == 1 and r.balls[1].stuck == 0 and r.pace == 1 and kinds(r).lost == 1,
            "siege: a ball past the paddle costs a life, and a new one waits")
        -- with two in the air, losing one costs nothing
        r.balls = { { x = 400, y = H - 30, vx = 0, vy = 300 }, { x = 100, y = 300, vx = 0, vy = -100 } }
        r.state = "play"
        ticks(r, 200)
        check(r.lives == 2 and #r.balls == 1 and r.state == "play", "siege: with another ball still up, losing one costs nothing")
        r.lives = 1
        ball(r, 400, H - 30, 0, 300)
        ticks(r, 200)
        check(r.lives == 0 and r.state == "over" and r:Launch() == false, "siege: the last life ends the run")
        r:Step(1, 300)
        check(r.state == "over", "siege: (and it stays over)")
    end

    -- a wall down: a bonus, three upgrades to pick from, then the next tier
    do
        local r = wall("y............")
        r:Destroy(r.grid[1][1])
        r.state = "play"
        r:Tick(STEP)
        local o = r.offers
        check(r.state == "choose" and r.cleared == 1 and r.score == 10 + 100 and #o == 3 and o[1] ~= o[2] and o[2] ~= o[3] and o[1] ~= o[3]
            and Siege.UPGRADE[o[1]] and #r.balls == 0, "siege: a wall down pays a bonus and offers three different upgrades")
        check(r:Launch() == false and r:Choose(0) == false and r:Choose(4) == false, "siege: nothing else until one is picked")
        local key = o[1]
        local lives = r.lives
        check(r:Choose(1) == true and r:Has(key) == 1 and r.stage == 2 and r.level >= 6 and r.level <= 10 and r.state == "serve"
            and r.lives == lives + (key == "life" and 1 or 0) and near(r.speed, Siege.SPEED * 1.04 * 0.92 ^ r:Has("slow"), 1e-6),
            "siege: picking one moves on to a second-tier wall, a little faster")
        local distinct = true
        for seed = 1, 60 do
            local x = Run.New(seed):Offers()
            if #x ~= 3 or x[1] == x[2] or x[2] == x[3] or x[1] == x[3] then distinct = false end
        end
        check(distinct, "siege: the three offered are never the same one twice")
        local m = Run.New(3)
        for _, u in ipairs(Siege.UPGRADES) do m.upgrades[u[1]] = u[4] end
        m.upgrades.gold = 1
        local left = m:Offers()
        check(#left == 1 and left[1] == "gold", "siege: an upgrade taken as often as it can be isn't offered")
        local fast = Run.New(3)
        fast.stage = 59
        fast:NextStage(1)
        check(near(fast.speed, Siege.SPEED * Siege.MAX_SPEED_UP, 1e-6), "siege: the speed-up stops somewhere")
    end

    -- the upgrades
    do
        local r = Run.New(5)
        r.upgrades.wide = 2
        check(near(r:PaddleW(), Siege.PADDLE_W * 1.3), "siege: Longer Ram widens the paddle")
        r.upgrades.wide = 99
        check(r:PaddleW() == Siege.MAX_PADDLE, "siege: (up to a point)")
        local t = Run.New(5)
        t.upgrades.twin = 2
        t:Serve()
        check(#t.balls == 3 and t.balls[2].stuck ~= t.balls[3].stuck and t.balls[2].stuck ~= 0, "siege: Second Shot starts a wall with more balls on the paddle")
        t:Launch()
        check(t.balls[1].vy < 0 and t.balls[2].vy < 0 and t.balls[3].vy < 0 and t.balls[2].vx ~= t.balls[3].vx, "siege: which all fire, each at its own angle")
        local l = Run.New(5)
        l.offers, l.state = { "life" }, "choose"
        l:Choose(1)
        check(l.lives == Siege.LIVES + 1, "siege: Field Medic is a life right away")
        local sl = Run.New(5)
        sl.upgrades.slow = 2
        sl.stage = 0
        sl:NextStage(1)
        check(near(sl.speed, Siege.SPEED * 0.92 * 0.92, 1e-6), "siege: Steady Hands slows the balls")
        -- Safety Net: one save a wall
        local n = wall("y............")
        n.upgrades.net = 1
        n.stage = 0
        n:NextStage(n.level)
        n.paddleX = 100
        local b = ball(n, 400, H - 30, 0, 300)
        ticks(n, 100)
        check(n.net == 0 and b.vy < 0 and n.lives == 3 and kinds(n).net == 1 and #n.balls == 1, "siege: the Safety Net sends one lost ball back")
        b = ball(n, 400, H - 30, 0, 300)
        ticks(n, 200)
        check(n.lives == 2, "siege: once a wall")
        -- Tar Paddle is gone (0.19.0): a ball always comes straight back off the paddle
        local s = wall("y............")
        s.upgrades.sticky = 1
        s.paddleX = 280
        b = ball(s, 300, Siege.PADDLE_Y - 20, 0, 300)
        ticks(s, 40)
        check(b.stuck == nil and b.vy < 0 and b.vx > 0 and Siege.UPGRADE.sticky == nil and #Siege.UPGRADES == 9 and Siege.UPGRADE_ITEMS.sticky == nil,
            "siege: no Tar Paddle: the ball bounces off the paddle and isn't an upgrade any more")
    end

    -- pickups: sometimes a broken brick drops one, and the paddle catches it
    do
        local r = wall("rrrrrrrrrrrrr", "............y")
        r.rand = function() return 0 end
        r:Destroy(r.grid[1][1])
        check(#r.pickups == 1 and r.pickups[1].kind == "multi" and r.pickups[1].x == GX + BW / 2, "siege: a broken brick can drop a pickup")
        r.rand = function() return 0.99 end
        r:Destroy(r.grid[1][2])
        check(#r.pickups == 1, "siege: (most don't)")
        r.upgrades.lucky = 3
        check(Siege.DROP * (1 + 0.5 * 3) > Siege.DROP * 2, "siege: Scavenger makes them commoner")
        -- it falls; under the paddle it's caught: three balls where there was one
        local b = ball(r, 300, 200, 100, -200)
        r.paddleX = r.pickups[1].x
        local y0 = r.pickups[1].y
        ticks(r, 60)
        check(r.pickups[1].y > y0, "siege: it falls")
        r.pickups[1].y = Siege.PADDLE_Y - 9
        ticks(r, 4)
        check(#r.pickups == 0 and #r.balls == 3 and kinds(r).catch == 1 and near(speedOf(r.balls[2]), speedOf(b), 1e-6), "siege: caught, More balls makes three of one")
        r.pickups = { { kind = "wide", x = r.paddleX, y = Siege.PADDLE_Y } }
        ticks(r, 2)
        check(near(r:PaddleW(), Siege.PADDLE_W * Siege.WIDE_MULT) and r.wide > 0, "siege: Wide paddle widens it for a while")
        r.wide = 0.001
        ticks(r, 2)
        check(r:PaddleW() == Siege.PADDLE_W, "siege: then it's back")
        r.pickups = { { kind = "life", x = r.paddleX, y = Siege.PADDLE_Y } }
        ticks(r, 2)
        check(r.lives == Siege.LIVES + 1, "siege: Extra life is one")
        r.pickups = { { kind = "life", x = r.paddleX + 200, y = Siege.PADDLE_Y } }
        ticks(r, 400)
        check(#r.pickups == 0 and r.lives == Siege.LIVES + 1, "siege: one that's missed is gone")
        for i = 1, 6 do r.pickups = { { kind = "multi", x = r.paddleX, y = Siege.PADDLE_Y } } ticks(r, 2) end
        check(#r.balls <= Siege.MAX_BALLS and #r.balls >= 5, "siege: only so many balls at once")
    end

    -- the same seed and the same hands play the same run; a hand that follows the ball brings a wall down
    do
        local function play(seed, level, limit)
            local r = Run.New(seed)
            r.stage = 0
            r:NextStage(level)
            local t = 0
            while r.state ~= "choose" and r.state ~= "over" and t < limit do
                if r.state == "serve" then r:Launch() end
                local low
                for _, b in ipairs(r.balls) do
                    if not b.stuck and (not low or b.y > low.y) then low = b end
                end
                r:Step(0.02, (low and low.x or W / 2) + 25 * math.sin(t * 0.9))
                t = t + 0.02
            end
            return r, t
        end
        local a, ta = play(9, 4, 400)
        local b, tb = play(9, 4, 400)
        check(a.state == "choose" and a.left == 0 and ta < 400, "siege: following the ball brings the Checkerboard down")
        check(a.score == b.score and ta == tb and a.lives == b.lives, "siege: the same seed and the same hands play out the same")
        local steel = play(9, 26, 600)
        check(steel.state == "choose", "siege: and a wall with steel in it")
    end

    -- our best, and the guild's hiscores
    do
        local me = Sync:Me()
        local def = Sync.collections.siege
        local store = Sync:Store("siege")
        for id in pairs(store) do store[id] = nil end
        ns.db.games.siege = nil
        check(def ~= nil and def.code == "b" and Siege:Finish({ cleared = 0, score = 0 }) == false and Siege.Saved().runs == 1 and count(store) == 0,
            "siege: a run that broke nothing is counted, not a best")
        check(Siege:Finish({ cleared = 4, score = 900 }) == true and Siege:Finish({ cleared = 4, score = 800 }) == false
            and Siege:Finish({ cleared = 4, score = 1200 }) == true and Siege:Finish({ cleared = 3, score = 99999 }) == false
            and Siege.Saved().stage == 4 and Siege.Saved().score == 1200 and store[me].stage == 4 and store[me].score == 1200 and Siege:Publish() == false,
            "siege: the furthest run is kept (points break a tie) and shared with the guild")
        local now = ns.Now()
        local function rec(who, stage, score, extra)
            local r = { id = who, rev = now, by = who, author = who, t = now, stage = stage, score = score }
            for k, v in pairs(extra or {}) do r[k] = v end
            return r
        end
        check(Sync:Apply(def, rec("Raider03-Realm", 6, 4000)) and Sync:Apply(def, rec("Raider04-Realm", 6, 5200)) and Sync:Apply(def, rec("Raider05-Realm", 9, 100)),
            "siege: other addons' scores are taken")
        check(not Sync:Apply(def, rec("Raider06-Realm", 2, 5, { by = "Raider07-Realm" })) and not Sync:Apply(def, rec("Raider06-Realm", -1, 5))
            and not Sync:Apply(def, rec("Raider06-Realm", 2.5, 5)) and not Sync:Apply(def, rec("Raider06-Realm", 2, -1))
            and not Sync:Apply(def, rec("Raider06-Realm", 2, 5, { id = "x" })), "siege: someone else's, or one that makes no sense, is refused")
        local board = Siege:Leaderboard()
        check(#board == 4 and board[1].author == "Raider05-Realm" and board[2].author == "Raider04-Realm" and board[3].author == "Raider03-Realm"
            and board[4].author == me, "siege: furthest first, then most points")
        for id in pairs(store) do store[id] = nil end
        Sync.index = nil
        ns.db.games.siege = nil
        STUB.sent = {}
    end

    -- on screen
    do
        local Games, UI, Lode = ns.Games, ns.UI, ns.Lode
        ns.Editor:ShowTab("home")
        Siege.run = nil
        SlashCmdList.POGRAID("siege")
        local view = Games.views.siege
        check(ns.Editor.currentTab == "games" and Games.mode == "siege" and view and view:IsVisible() and Games.modeTabs.siege.selected
            and not Games.views.lode:IsShown() and not Games.board:IsShown(), "siege: /pog siege opens its tab on Games")
        SlashCmdList.POGRAID("home")
        SlashCmdList.POGRAID("siegebreaker")
        check(Games.mode == "siege" and view:IsVisible(), "siege: (/pog siegebreaker too)")
        local board, side, o = Siege.board, Siege.side, Siege.overlay
        local L = Siege.layout
        check(o:IsShown() and o.title:GetText() == "Siegebreaker" and o.start.label:GetText() == "Start run" and o.sub:GetText():find("three lives", 1, true)
            and o.scoreTitle:IsShown() and o.noScores:IsShown() and side.best:GetText() == "No runs yet" and not side.scoresBtn:IsEnabled(),
            "siege: before a run it says how to play, with the guild's hiscores")
        local pl, pt = STUB.rect(Games.page)
        local bl, bt, bw, bh = STUB.rect(board)
        local sl, st, sw, sh = STUB.rect(side)
        check(near(bl - pl, 12) and bw == W and bh == H and near(sl - (bl + bw), 8) and near(sl + sw, pl + 890) and near(st, bt) and near(sh, bh)
            and near(pt - (bt - bh), ns.PAGE_H - 12), "siege layout: the board and the run card fill the page side by side")
        -- the game tabs fit, and Sapper Sweeper's difficulty buttons still clear them
        -- (0.20.0: Angler's tab ran under the three difficulty buttons, Jake's screenshot; there is one now, a drop-down)
        local lastTab = Games.modeTabs[Games.MODES[#Games.MODES].key]
        local tl, _, tw = STUB.rect(lastTab)
        local el, _, ew = STUB.rect(Games.levelBtn)
        check(Games.MODES[5].key == "siege" and Games.MODES[#Games.MODES].key == "angler" and near(el + ew, pl + 890) and ew == Games.layout.LEVEL_W and Games.levelButtons == nil,
            "siege layout: one difficulty button, ending at the margin")
        check(el >= tl + tw + 6, "siege layout: Sapper Sweeper's difficulty button clears the last game's tab: " .. tostring(el - pl) .. " vs " .. tostring(tl + tw - pl))
        do
            local realShow, menu, anchor = ns.UI.ShowMenu, nil, nil
            ns.UI.ShowMenu = function(a, e) anchor, menu = a, e end
            Games:SetMode("sweeper")
            Games:NewGame("journeyman")
            STUB.Script(Games.levelBtn, "OnClick")
            ns.UI.ShowMenu = realShow
            check(anchor == Games.levelBtn and #menu == 3 and menu[1].text == "Apprentice  (9x9)" and menu[3].text:find("Expert", 1, true) and menu[2].color ~= nil
                and menu[1].color == nil and Games.levelBtn.label:GetText() == "Journeyman", "games: the difficulty button says the level and opens a menu of the three")
            menu[3].func()
            check(Games.level == "expert" and Games.levelBtn.label:GetText() == "Expert" and Games:LevelMenu()[3].color ~= nil and Games:LevelMenu()[2].color == nil,
                "games: picking one starts a game on it")
            Games:NewGame("apprentice")
            Games:SetMode("siege")
        end

        -- Start run: the wall is drawn, the paddle waits under the mouse
        STUB.cursorX, STUB.cursorY = bl + 200, bt - 300
        STUB.Script(o.start, "OnClick")
        local r = Siege.run
        STUB.Script(board, "OnUpdate", 0.016)
        check(r and r.state == "serve" and not o:IsShown() and side.stage:GetText() == "1" and side.wallName:GetText() == r.name
            and side.score:GetText() == "0" and side.left:GetText() == r.left .. " left" and Siege.banner:IsShown()
            and Siege.banner:GetText() == "Wall 1: " .. r.name and Siege.hint:GetText() == "Click to fire", "siege: Start run puts up wall 1 and says what to do")
        local shown, placed = 0, true
        for i, k in ipairs(r.bricks) do
            local a = Siege.brickArt[i]
            if a.face:IsShown() then
                shown = shown + 1
                local l, t, w, h = STUB.rect(a.face)
                if not near(l + w / 2 - bl, k.x + BW / 2, 0.01) or not near(bt - (t - h / 2), k.y + BH / 2, 0.01) or w > BW - 2 or h > BH - 2 then placed = false end
            end
        end
        check(shown == #r.bricks and placed, "siege: every brick is drawn in its place, inside its cell")
        local pips = 0
        for _, pip in ipairs(side.pips) do if pip:IsShown() then pips = pips + 1 end end
        local xl, _, xw = STUB.rect(Siege.paddle.bar)
        local gl, gt, gw, gh = STUB.rect(Siege.ballArt[1])
        check(pips == 3 and near(r.paddleX, 200) and near(xl + xw / 2 - bl, 200, 0.01) and Siege.ballArt[1]:IsShown()
            and near(gl + gw / 2 - bl, 200, 0.01) and near(bt - (gt - gh / 2), Siege.PADDLE_Y - Siege.BALL_R, 0.01) and Siege.ballArt[1].glow:IsShown(),
            "siege: three lives, the paddle under the mouse, the ball glowing on it")
        STUB.cursorX = bl - 400
        STUB.Script(board, "OnUpdate", 0.016)
        local hw = r:PaddleW() / 2
        xl = STUB.rect(Siege.paddle.bar)
        local ll = STUB.rect(Siege.paddle.left)
        check(near(r.paddleX, hw) and ll >= bl - 0.01, "siege: the paddle stops at the board's edge when the mouse goes past it")
        -- a click off the board still fires while the ball waits
        local c = Siege.catcher
        local cl, ct, cw, ch = STUB.rect(c)
        check(c:IsShown() and near(bl - cl, L.CATCH.side) and near(ct, bt) and near((cl + cw) - (sl + sw), L.CATCH.side)
            and c:GetFrameLevel() < board:GetFrameLevel(), "siege: while the ball waits, a click well off the board still counts")
        STUB.Script(c, "OnClick")
        check(r.state == "play" and not c:IsShown() and not Siege.banner:IsShown() and r.balls[1].vy < 0, "siege: which fires it")
        STUB.Script(c, "OnClick")
        STUB.cursorX = bl + 280
        for _ = 1, 4 do STUB.Script(board, "OnUpdate", 0.016) end
        local art = Siege.ballArt[1]
        gl, gt, gw, gh = STUB.rect(art)
        check(near(gl + gw / 2 - bl, r.balls[1].x, 0.01) and near(bt - (gt - gh / 2), r.balls[1].y, 0.01) and art.trail[1]:IsShown()
            and art.trail[2]:IsShown(), "siege: the ball is drawn where it is, sparks behind it")
        -- a brick breaking: it flashes out, and the card keeps count
        local k = r.bricks[1]
        local before = r.left
        r:Destroy(k)
        STUB.Script(board, "OnUpdate", 0.01)
        local a = Siege.artOf[k]
        check(a.breaking ~= nil and a.face:IsShown() and side.left:GetText() == (before - 1) .. " left" and side.score:GetText() == Lode.Commas(r.score)
            and side.bar.fill:GetWidth() > 1, "siege: a broken brick flashes, and the card keeps count")
        STUB.Script(board, "OnUpdate", L.BREAK + 0.05)
        check(not a.face:IsShown() and not a.flash:IsShown() and a.breaking == nil, "siege: then it's gone")
        -- framed bricks, steel, powder and gold each look their part
        local saved = Siege.LEVELS[1]
        Siege.LEVELS[1] = { name = "Looks", rows = { "rR%#*$.......", "............y" } }
        r.stage = 0
        r:NextStage(1)
        Siege.LEVELS[1] = saved
        STUB.Script(board, "OnUpdate", 0.016)
        local arts = Siege.brickArt
        check(arts[1].face:GetWidth() == BW - 2 and arts[2].face:GetWidth() < arts[1].face:GetWidth() and arts[3].face:GetWidth() < arts[2].face:GetWidth()
            and arts[2].frame.__color[1] < arts[2].face.__color[1], "siege: a brick that takes more hits has a darker frame round a smaller face")
        check(not arts[1].glow:IsShown() and not arts[4].glow:IsShown() and arts[5].glow:IsShown() and arts[6].glow:IsShown()
            and arts[6].face.__color[2] == Siege.GOLD[2], "siege: powder and gold glow; plain bricks and steel don't")
        r.grid[1][2].hp = 1
        r.dirty = true
        STUB.Script(board, "OnUpdate", 0.016)
        check(arts[2].face:GetWidth() == BW - 2, "siege: a framed brick down to its last hit looks plain")
        -- a pickup falls and is caught: a word floats up off the paddle
        STUB.Script(board, "OnClick")
        r.pickups = { { kind = "wide", x = 300, y = 200 } }
        STUB.Script(board, "OnUpdate", 0.016)
        local pa = Siege.pickupArt[1]
        local pkl, pkt, pkw, pkh = STUB.rect(pa)
        check(pa:IsShown() and pa.mark:GetText() == "<>" and near(pkl + pkw / 2 - bl, 300, 0.01) and near(bt - (pkt - pkh / 2), r.pickups[1].y, 0.01)
            and not Siege.pickupArt[2]:IsShown(), "siege: a pickup is drawn where it falls, with its mark")
        STUB.cursorX = bl + 300
        r.pickups[1].y = Siege.PADDLE_Y - 4
        STUB.sounds = {}
        STUB.Script(board, "OnUpdate", 0.016)
        local word
        for _, f in ipairs(Siege.floats) do if f:IsShown() and f:GetText() == "Wide paddle!" then word = f end end
        xl, _, xw = STUB.rect(Siege.paddle.bar)
        check(word and r.wide > 0 and not pa:IsShown() and xw > Siege.PADDLE_W and Siege.paddle.bar.__color[3] == 1, "siege: caught, it says so and the paddle changes")
        -- losing the ball: a life off the card
        r.balls = { { x = 30, y = H - 2, vx = 0, vy = 300 } }
        STUB.cursorX = bl + 400
        for _ = 1, 20 do STUB.Script(board, "OnUpdate", 0.02) end
        pips = 0
        for _, pip in ipairs(side.pips) do if pip:IsShown() then pips = pips + 1 end end
        check(r.lives == 2 and pips == 2 and r.state == "serve" and Siege.banner:IsShown(), "siege: a lost ball takes a life off the card, and the next one waits")
        -- New run in the middle of one asks twice
        r.score = 50
        STUB.Script(side.newRun, "OnClick")
        check(Siege.run == r and side.newRun.armed, "siege: New run in the middle of a run wants a second click")
        STUB.Script(side.newRun, "OnClick")
        check(Siege.run ~= r and Siege.run.stage == 1, "siege: which starts over")
        r = Siege.run

        -- a wall down: three tiles, pick one, the next wall
        for _, x in ipairs(r.bricks) do r:Destroy(x) end
        STUB.Script(board, "OnClick")
        STUB.sounds = {}
        STUB.Script(board, "OnUpdate", 0.016)
        check(r.state == "choose" and o:IsShown() and o.title:GetText() == "Wall 1 is down" and o.tiles[1]:IsShown() and o.tiles[3]:IsShown()
            and o.tiles[2].name:GetText() == Siege.UPGRADE[r.offers[2]][2] and o.tiles[2].icon:GetTexture() == Siege.UpgradeIcon(r.offers[2])
            and not o.start:IsShown() and not o.scoreTitle:IsShown() and not c:IsShown(), "siege: a wall down shows three upgrades to pick from")
        local picked = r.offers[2]
        STUB.Script(o.tiles[2], "OnClick")
        check(r.stage == 2 and r:Has(picked) == 1 and not o:IsShown() and side.stage:GetText() == "2" and side.ups[1]:IsShown()
            and side.ups[1].name:GetText() == Siege.UPGRADE[picked][2] and not side.noUps:IsShown() and Siege.banner:GetText() == "Wall 2: " .. r.name,
            "siege: picking one puts up the next wall and lists it")
        STUB.Script(side.ups[1], "OnEnter")
        check(GameTooltip.shown and GameTooltip.lines[1] == Siege.UPGRADE[picked][2], "siege: hovering an upgrade says what it does")
        STUB.Script(side.ups[1], "OnLeave")
        -- the legend, and it gives way to a long list of upgrades
        check(#side.legend == 5 and side.legend[1]:IsShown() and side.legend[2].name:GetText() == "Steel" and side.legend[2].what:GetText() == "never breaks",
            "siege: the card says what the bricks and pickups are")
        for _, u in ipairs(Siege.UPGRADES) do r.upgrades[u[1]] = 1 end
        r.dirty = true
        STUB.Script(board, "OnUpdate", 0.016)
        check(side.ups[#Siege.UPGRADES]:IsShown() and side.ups[#Siege.UPGRADES + 1] == nil and not side.legend[1]:IsShown(),
            "siege: (it gives way if the upgrades reach it)")
        r.upgrades = {}
        -- the Safety Net shows along the bottom while there is one
        r.net = 1
        r.dirty = true
        STUB.Script(board, "OnUpdate", 0.016)
        check(Siege.netLine:IsShown(), "siege: the Safety Net shows along the bottom")
        r.net = 0
        r.dirty = true
        STUB.Script(board, "OnUpdate", 0.016)
        check(not Siege.netLine:IsShown(), "siege: until it's used")

        -- Hiscores in the middle of a run: only while a ball waits; no ball fires while they're up
        r.balls = {}
        r.lives = 3
        r:Serve()
        r.dirty = true
        STUB.Script(board, "OnUpdate", 0.016)
        check(side.scoresBtn:IsEnabled(), "siege: (a ball waiting)")
        STUB.Script(side.scoresBtn, "OnClick")
        check(o:IsShown() and o.title:GetText() == "Hiscores" and o.start.label:GetText() == "Back" and not c:IsShown(), "siege: the Hiscores button shows them over the wall")
        STUB.Script(board, "OnClick")
        check(r.state == "serve", "siege: no ball fires while they're up")
        STUB.Script(o.start, "OnClick")
        check(Siege.run == r and not o:IsShown() and c:IsShown(), "siege: Back returns to the same run")
        STUB.Script(board, "OnClick")
        check(r.state == "play" and not side.scoresBtn:IsEnabled(), "siege: the button waits while the ball is in play")

        -- the run ending: how it went, our best, on the guild's hiscores
        local me = Sync:Me()
        r.cleared, r.score, r.lives = 1, 430, 1
        r.balls = { { x = 30, y = H - 2, vx = 0, vy = 300 } }
        STUB.cursorX = bl + 400
        for _ = 1, 20 do STUB.Script(board, "OnUpdate", 0.02) end
        check(r.state == "over" and o:IsShown() and o.title:GetText() == "New best!" and o.start.label:GetText() == "New run"
            and o.sub:GetText() == ("Broke 1 wall for 430 points. %s held."):format(r.name) and side.best:GetText() == "Best: wall 1, 430 pts"
            and not Siege.paddle.bar:IsShown() and not Siege.ballArt[1]:IsShown() and not Siege.brickArt[1].face:IsShown(),
            "siege: the run over: how it went, our best, the board cleared away")
        local sc = o.scores
        check(Sync:Store("siege")[me] and Sync:Store("siege")[me].stage == 1 and sc[1]:IsShown() and sc[1].name:GetText() == "Jake"
            and sc[1].stage:GetText() == "wall 1" and sc[1].score:GetText() == "430 pts" and sc[1].mine:IsShown() and not o.noScores:IsShown(),
            "siege: and it's on the guild's hiscores, marked as ours")
        local now = ns.Now()
        for i = 1, 9 do
            local who = ("Deep%02d-Realm"):format(i)
            Sync:Apply(Sync.collections.siege, { id = who, rev = now, by = who, author = who, t = now, stage = 20 + i, score = 10 })
        end
        check(sc[1].name:GetText() == "Deep09" and sc[1].stage:GetText() == "wall 29" and sc[8].name:GetText() == "Jake" and sc[8].rank:GetText() == "10."
            and sc[8].mine:IsShown() and not sc[7].mine:IsShown(), "siege: off the bottom of the list ours still shows, with its real place")
        STUB.Script(o.start, "OnClick")
        check(Siege.run ~= r and Siege.run.state == "serve" and not o:IsShown(), "siege: New run from there starts again")
        -- a run that isn't our best says so
        r = Siege.run
        r.lives = 1
        STUB.Script(board, "OnClick")
        r.balls = { { x = 30, y = H - 2, vx = 0, vy = 300 } }
        for _ = 1, 20 do STUB.Script(board, "OnUpdate", 0.02) end
        check(r.state == "over" and o.title:GetText() == "Out of lives" and o.sub:GetText():find("Broke 0 walls", 1, true) and Siege.Saved().runs == 2
            and Siege.Saved().stage == 1, "siege: a run that isn't our best says so")
        -- a run is kept through a logout or a disconnect, like Poggle's
        do
            local function kept() return Siege.Saved().run end
            check(kept() == nil, "saved runs: a Siege run that's over isn't kept")
            Siege:NewRun(21)
            local kr = Siege.run
            check(type(kept()) == "table" and kept().v == ns.VERSION and kept().run.state == "serve" and kept().run.rand == nil, "saved runs: a Siege run is kept as it starts")
            kr.score, kr.lives = 777, 2
            for _ = 1, 30 do STUB.Script(board, "OnUpdate", 0.02) end
            check(kept().run.score ~= 777, "saved runs: (not every frame)")
            for _ = 1, 25 do STUB.Script(board, "OnUpdate", 0.02) end
            check(kept().run.score == 777 and kept().run.lives == 2, "saved runs: and again every second it's up")
            -- a ball in play, a pickup falling: back in game the ball is on the paddle and nothing is falling
            STUB.Script(board, "OnClick")
            kr.pickups = { { x = 100, y = 100, kind = Siege.PICKUPS[1][1] } }
            kr.score = 800
            local left, stage = kr.left, kr.stage
            local guild = ns.db.guild
            STUB.Fire("PLAYER_LOGOUT")
            ns.db.guild = guild
            check(kr.state == "play" and kept().run.state == "play" and kept().run.score == 800, "saved runs: kept on the way out, ball in the air")
            check(Siege:Resume() == false, "saved runs: (nothing to pick up with a run already up)")
            Siege.run = nil
            Siege.resumed = nil
            Siege:Refresh() -- (the page drawn for the first time after logging in)
            check(Siege.resumed == true and Siege.run ~= nil and Siege.run ~= kr and Siege.run.score == 800 and not o:IsShown(),
                "saved runs: opening Siege after logging in picks the run up")
            Siege.run = nil
            Siege:Refresh()
            check(Siege.run == nil, "saved runs: (only then)")
            check(Siege:Resume() == true and Siege.run ~= kr and getmetatable(Siege.run) == Siege.Run and Siege.run.state == "serve" and Siege.run.score == 800
                and Siege.run.lives == 2 and Siege.run.stage == stage and Siege.run.left == left and #Siege.run.pickups == 0 and Siege.run.balls[1].stuck == 0,
                "saved runs: back in game the Siege run is picked up, the ball on the paddle again and no life lost")
            Siege:Refresh()
            check(not o:IsShown(), "saved runs: and it's on the board, ready to serve")
            -- out of the saved file a brick met twice is two bricks (Jake: "bricks are not disappearing when hit")
            do
                local function flat(v)
                    if type(v) ~= "table" then return v end
                    local out = {}
                    for k, x in pairs(v) do out[k] = flat(x) end
                    return out
                end
                Siege.Saved().run = flat(kept())
                check(kept().run.grid[kept().run.bricks[1].r][kept().run.bricks[1].c] ~= kept().run.bricks[1], "saved runs: (the saved file's bricks, apart)")
                Siege.run = nil
                check(Siege:Resume() == true, "saved runs: a Siege run out of the saved file is picked up")
                local r, one, cells = Siege.run, true, 0
                for _, k in ipairs(r.bricks) do
                    if r.grid[k.r][k.c] ~= k then one = false end
                end
                for row = 1, Siege.ROWS do
                    for _ in pairs(r.grid[row]) do cells = cells + 1 end
                end
                check(one and cells == #r.bricks, "saved runs: and each brick on the board is the one the ball hits")
                local before = r.left
                r:Launch()
                for _ = 1, 20000 do
                    if r.left < before or r.state ~= "play" then break end
                    r:Step(0.02, r.balls[1] and r.balls[1].x or 300)
                end
                local gone = 0
                for _, k in ipairs(r.bricks) do if k.gone then gone = gone + 1 end end
                check(r.left < before and gone == before - r.left, "saved runs: so a brick the ball breaks is gone from the board")
                Siege:Keep()
            end
            kept().v = "0.0.1"
            Siege.run = nil
            check(Siege:Resume() == false and kept() == nil, "saved runs: a Siege run from another version of the addon is dropped")
            Siege:Refresh()
        end

        local store = Sync:Store("siege")
        for id in pairs(store) do store[id] = nil end
        Sync.index = nil
        STUB.sent, STUB.sounds = {}, {}
        Siege.run = nil
        ns.db.games.siege = nil
        Siege:Refresh()
        STUB.cursorX, STUB.cursorY = 0, 0
        Games:SetMode("wowdle")
        ns.Editor:ShowTab("home")
    end
end

-- 0.17.0: Activity lines that are cut off show whole on hover ---------------------------------------
do
    local Home = ns.Home
    local G = ns.db.guild
    ns.Editor:ShowTab("home")
    G.players["Verylongname Withasurname"] = { inGuild = true, class = "MAGE", level = 23 }
    table.insert(G.feed, 1, { t = ns.Now() - 300, kind = "level", name = "Verylongname Withasurname", value = 23 })
    table.insert(G.feed, 1, { t = ns.Now(), kind = "join", name = "Verylongname Withasurname" })
    table.insert(G.feed, 1, { t = ns.Now() - 7200, kind = "level", name = "Verylongname Withasurname", value = 24, away = true })
    Home.feedCard.offset = 0
    Home:Refresh()
    local rows = Home.feedCard.rows
    local away, join, level = rows[1], rows[2], rows[3]
    GameTooltip:Hide()
    STUB.Script(level, "OnEnter")
    check(not GameTooltip.shown, "activity: a line that fits has no tooltip")
    level.text.__truncated = true
    STUB.Script(level, "OnEnter")
    check(GameTooltip.shown and GameTooltip.lines[1]:find("Withasurname", 1, true) and GameTooltip.lines[1]:find("reached level 23", 1, true)
        and GameTooltip.lines[2] == "5m ago", "activity: hovering a line that's cut off shows all of it, and when")
    STUB.Script(level, "OnLeave")
    check(not GameTooltip.shown, "activity: (and it goes when the mouse does)")
    join.text.__truncated = true
    STUB.Script(join, "OnEnter")
    check(GameTooltip.lines[1]:find("joined the guild", 1, true) and GameTooltip.lines[2] == "just now", "activity: one from this minute says just now")
    STUB.Script(join, "OnLeave")
    away.text.__truncated = true
    STUB.Script(away, "OnEnter")
    check(GameTooltip.shown and GameTooltip.lines[1]:find("reached level 24", 1, true) and GameTooltip.lines[2] == nil, "activity: one from while we were away has no time to give")
    STUB.Script(away, "OnLeave")
    level.text.__truncated, join.text.__truncated, away.text.__truncated = nil, nil, nil
    for _ = 1, 3 do table.remove(G.feed, 1) end
    G.players["Verylongname Withasurname"] = nil
    ns.Attendance.keyCache = nil
    Home:Refresh()
end

-- 0.18.0: the kill on sight list -----------------------------------------------------------------
do
    local Kos, Sync, T = ns.Kos, ns.Sync, ns.GroupToast
    local G = ns.db.guild
    local me = Sync:Me()
    local mate
    for name, p in pairs(G.players) do
        if p.inGuild and name ~= me and (not mate or name < mate) then mate = name end
    end
    local now = ns.Now()
    local store = Sync:Store("kos")
    for id in pairs(store) do store[id] = nil end
    Kos.index, Kos.spotted, Kos.told = nil, {}, {}
    T.notes = {}
    if T.frame then T.frame:Hide() end

    check(Kos.Key("  Grom   Hellscream ") == "grom hellscream" and Kos.Key("   ") == nil, "kos: a name is filed in lower case with single spaces")
    local n1, r1 = Kos.Parse("Grom Hellscream camping STV")
    local n2, r2 = Kos.Parse("Grom, ganks lowbies")
    local n3, r3 = Kos.Parse("  Grom Hellscream ")
    check(n1 == "Grom Hellscream" and r1 == "camping STV" and n2 == "Grom" and r2 == "ganks lowbies" and n3 == "Grom Hellscream" and r3 == "",
        "kos: the first two words are the name (or up to a comma), the rest is why")

    check(ns.db.settings.kosAlerts == true, "kos: alerts are on by default")
    STUB.printed = {}
    SlashCmdList.POGRAID("kos Grom Hellscream camping STV")
    local rec = store["grom hellscream"]
    check(rec and rec.name == "Grom Hellscream" and rec.note == "camping STV" and rec.author == me and not rec.deleted
        and printedContains("Kill on sight:|r Grom Hellscream (camping STV)"), "kos: /pog kos Name Surname reason marks them")
    check(not (T.frame and T.frame:IsShown()), "kos: no pop-up for a mark of our own")
    local again, why = Kos:Add("grom  hellscream", "")
    check(again == nil and why:find("already on the list", 1, true), "kos: nobody is marked twice")
    local guildie, whyNot = Kos:Add(mate, "")
    local self_, whySelf = Kos:Add(ns.PlayerName(), "")
    check(guildie == nil and whyNot:find("in the guild", 1, true) and self_ == nil and whySelf:find("in the guild", 1, true),
        "kos: guildies can't be marked")
    check(select(2, Kos:Add("   ", "")) == "Whose name?" and select(2, Kos:Add(("x"):rep(41), "")) == "That name is too long.", "kos: a mark needs a name that fits")
    check(Kos:Find("Grom Hellscream") == rec and Kos:Find("grom") == rec and Kos:Find("Grommash") == nil and Kos:Find("Grom Other") == nil,
        "kos: found by whole name or by first name alone")
    local solo = Kos:Add("Zug", "")
    check(solo and Kos:Find("Zug Zugson") == solo and Kos:Find("zug") == solo, "kos: a mark of a first name matches anyone with it")

    -- what other addons would accept
    local def = Sync.collections.kos
    local realOfficer = Sync.IsOfficer
    Sync.IsOfficer = function() return false end
    check(not Sync:Apply(def, { id = "thrall", rev = now + 5, by = mate, author = me, t = now, name = "Thrall" }), "kos: only whoever marked them (or an officer) changes a mark")
    Sync.IsOfficer = function(_, who) return who == mate end
    check(Sync:Apply(def, { id = "thrall", rev = now + 5, by = mate, author = me, t = now - 9999, name = "Thrall" }), "kos: (an officer may)")
    Sync.IsOfficer = realOfficer
    check(not Sync:Apply(def, { id = "garrosh", rev = now + 5, by = mate, author = mate, t = now, name = "Someone Else" }), "kos: the id has to be the name")
    check(not Sync:Apply(def, { id = "garrosh", rev = now + 5, by = mate, author = mate, t = now, name = "Garrosh", note = ("x"):rep(61) }),
        "kos: a reason longer than the limit is refused")
    store["thrall"] = nil
    Kos.index = nil

    -- a guildie marks someone: a pop-up, once, and only for a fresh one
    T.notes = {}
    if T.frame then T.frame:Hide() end
    check(Sync:Apply(def, { id = "rend blackhand", rev = now + 1, by = mate, author = mate, t = now, name = "Rend Blackhand", note = "corpse camper" }),
        "kos: a guildie's mark is taken")
    local f = T.frame
    check(f and f:IsShown() and f.note and f.text:GetText():find("marked", 1, true) and f.text:GetText():find("Rend Blackhand", 1, true)
        and f.text:GetText():find("kill on sight", 1, true) and f.sub:GetText() == "corpse camper" and f.icon:GetTexture() == Kos.ICON,
        "kos: a pop-up when a guildie marks someone")
    f:Hide()
    Sync:Apply(def, { id = "rend blackhand", rev = now + 2, by = mate, author = mate, t = now, name = "Rend Blackhand", note = "still at it" })
    check(not f:IsShown() and #T.notes == 0 and store["rend blackhand"].note == "still at it", "kos: (once: a change to the reason doesn't pop up again)")
    Sync:Apply(def, { id = "old one", rev = now + 1, by = mate, author = mate, t = now - Kos.FRESH - 5, name = "Old One" })
    check(not f:IsShown() and #T.notes == 0 and Kos:Find("Old One"), "kos: a mark from a while ago arrives quietly")
    ns.db.settings.kosAlerts = false
    Sync:Apply(def, { id = "quiet one", rev = now + 1, by = mate, author = mate, t = now, name = "Quiet One" })
    check(not f:IsShown() and #T.notes == 0, "kos: no pop-ups with alerts off")
    ns.db.settings.kosAlerts = true

    -- coming across one (an earlier test took UnitLevel away)
    local realLevel = UnitLevel
    UnitLevel = function(unit) local u = STUB.units[unit] return u and u.level end
    STUB.printed, STUB.sounds = {}, {}
    STUB.units.target = { first = "Grom", last = "Hellscream", level = 34, race = "Orc", class = "Warrior" }
    STUB.Fire("PLAYER_TARGET_CHANGED")
    check(printedContains("Kill on sight:|r Grom Hellscream (Level 34 Orc Warrior: camping STV)") and STUB.sounds[1] == SOUNDKIT.RAID_WARNING
        and f:IsShown() and f.text:GetText():find("Grom Hellscream", 1, true) and f.sub:GetText() == "Level 34 Orc Warrior: camping STV",
        "kos: targeting someone on the list calls them out")
    f:Hide()
    STUB.printed, STUB.sounds = {}, {}
    STUB.Fire("PLAYER_TARGET_CHANGED")
    STUB.units.mouseover = STUB.units.target
    STUB.Fire("UPDATE_MOUSEOVER_UNIT")
    check(#STUB.printed == 0 and #STUB.sounds == 0 and not f:IsShown(), "kos: the same player isn't called out again straight away")
    Kos.spotted["grom hellscream"] = GetTime() - Kos.SPOT_EVERY
    STUB.Fire("UPDATE_MOUSEOVER_UNIT")
    check(#STUB.printed == 1 and f:IsShown(), "kos: but is a few minutes later (under the mouse counts too)")
    f:Hide()
    STUB.printed = {}
    STUB.units.nameplate3 = { first = "Rend", level = -1 }
    STUB.Fire("NAME_PLATE_UNIT_ADDED", "nameplate3")
    check(printedContains("Kill on sight:|r Rend Blackhand (Level ??: still at it)"), "kos: a nameplate with only a first name is enough")
    -- the same first name with another surname is somebody else (Jake: "got credit for KoS a guy with the same
    -- first name but not an exact match on first last")
    f:Hide()
    STUB.printed, STUB.sounds = {}, {}
    Kos.spotted = {}
    STUB.units.nameplate7 = { first = "Grom", last = "Other", level = 20, guid = "Player-1-GROMOTHER" }
    STUB.Fire("NAME_PLATE_UNIT_ADDED", "nameplate7")
    check(#STUB.printed == 0 and #STUB.sounds == 0 and not f:IsShown() and Kos.guids["Player-1-GROMOTHER"] == nil,
        "kos: the same first name with another surname is nobody on the list")
    STUB.units.nameplate7 = { first = "Zug", last = "Other", level = 20, guid = "Player-1-ZUGOTHER" }
    STUB.Fire("NAME_PLATE_UNIT_ADDED", "nameplate7")
    check(printedContains("Kill on sight:|r Zug") and Kos.guids["Player-1-ZUGOTHER"] == "zug", "kos: (a mark of a first name alone still fits any surname)")
    STUB.units.nameplate7 = { first = "Zug", level = 20, guid = "Player-1-ZUGBARE" }
    STUB.Fire("NAME_PLATE_UNIT_ADDED", "nameplate7")
    check(Kos.guids["Player-1-ZUGBARE"] == "zug", "kos: (and a first name alone is all of it)")
    f:Hide()
    STUB.printed = {}
    Kos.spotted = {}
    STUB.units.nameplate7 = nil
    f:Hide()
    STUB.printed = {}
    STUB.units.nameplate4 = { first = "Zug", last = "Zugson", npc = true }
    STUB.units.nameplate5 = { first = "Nobody", last = "Special" }
    STUB.Fire("NAME_PLATE_UNIT_ADDED", "nameplate4")
    STUB.Fire("NAME_PLATE_UNIT_ADDED", "nameplate5")
    check(#STUB.printed == 0, "kos: creatures and players who aren't on the list are left alone")
    -- someone on our own side can't be killed, so a mark that fits them calls nobody out (Jake: "Wally Wharf is KoS
    -- or nearby but its a gnome warrior? shouldnt be possible")
    do
        local n = 0
        for _ in pairs(Kos.guids) do n = n + 1 end
        Kos.spotted["grom hellscream"] = nil
        STUB.sounds = {}
        STUB.units.nameplate6 = { first = "Grom", last = "Hellscream", level = 34, race = "Gnome", class = "Warrior", faction = "Alliance", guid = "Player-1-GNOME" }
        STUB.Fire("NAME_PLATE_UNIT_ADDED", "nameplate6")
        local m = 0
        for _ in pairs(Kos.guids) do m = m + 1 end
        check(#STUB.printed == 0 and #STUB.sounds == 0 and not f:IsShown() and Kos.spotted["grom hellscream"] == nil and m == n and Kos.guids["Player-1-GNOME"] == nil,
            "kos: a player on our own side with a marked name isn't called out")
        STUB.units.nameplate6.faction = "Horde"
        STUB.Fire("NAME_PLATE_UNIT_ADDED", "nameplate6")
        check(#STUB.printed == 1 and f:IsShown() and Kos.guids["Player-1-GNOME"] == "grom hellscream", "kos: (the other side's is)")
        f:Hide()
        STUB.printed = {}
        Kos.spotted["grom hellscream"] = nil
        STUB.units.nameplate6.faction = nil
        STUB.Fire("NAME_PLATE_UNIT_ADDED", "nameplate6")
        check(#STUB.printed == 1, "kos: (and one whose side the game doesn't say)")
        f:Hide()
        STUB.printed = {}
        Kos.guids["Player-1-GNOME"] = nil
        STUB.units.nameplate6 = nil
    end
    -- in a battleground nobody is called out, but who they are is still noted for a kill (Jake: "let's hide KoS
    -- alerts in battlegrounds")
    do
        local was = STUB.instance
        Kos.spotted["grom hellscream"] = nil
        STUB.sounds = {}
        STUB.units.nameplate6 = { first = "Grom", last = "Hellscream", level = 34, race = "Orc", class = "Warrior", faction = "Horde", guid = "Player-1-BG" }
        STUB.instance = { "Warsong Gulch", "pvp" }
        STUB.Fire("NAME_PLATE_UNIT_ADDED", "nameplate6")
        check(#STUB.printed == 0 and #STUB.sounds == 0 and not f:IsShown() and Kos.spotted["grom hellscream"] == nil
            and Kos.guids["Player-1-BG"] == "grom hellscream", "kos: nobody is called out in a battleground (who they are is still noted)")
        STUB.instance = { "The Deadmines", "party" }
        STUB.Fire("NAME_PLATE_UNIT_ADDED", "nameplate6")
        check(#STUB.printed == 1 and f:IsShown(), "kos: (in a dungeon they still are)")
        f:Hide()
        STUB.printed = {}
        Kos.spotted["grom hellscream"] = nil
        STUB.instance = was
        STUB.Fire("NAME_PLATE_UNIT_ADDED", "nameplate6")
        check(#STUB.printed == 1 and f:IsShown(), "kos: (and out in the world)")
        f:Hide()
        STUB.printed = {}
        STUB.sounds = {}
        Kos.spotted["grom hellscream"] = nil
        Kos.guids["Player-1-BG"] = nil
        STUB.units.nameplate6 = nil
    end
    ns.db.settings.kosAlerts = false
    STUB.units.nameplate4.npc = nil
    STUB.Fire("NAME_PLATE_UNIT_ADDED", "nameplate4")
    check(#STUB.printed == 0 and not f:IsShown(), "kos: nothing is called out with alerts off")
    ns.db.settings.kosAlerts = true
    STUB.units = {}
    UnitLevel = realLevel

    -- the window
    SlashCmdList.POGRAID("kos")
    local w = Kos.frame
    local rows = Kos.list.rows
    check(w and w:IsShown() and w:GetFrameStrata() == "DIALOG" and rows[1].name:GetText() == "Grom Hellscream" and rows[1].note:GetText() == "camping STV"
        and rows[2].name:GetText() == "Old One" and not Kos.list.empty:IsShown(), "kos: /pog kos opens the list, by name")
    check(near(Kos.addButton:GetRight(), w:GetRight() - 12) and near(Kos.nameBox:GetLeft(), w:GetLeft() + 12)
        and near(Kos.noteBox:GetLeft() - Kos.nameBox:GetRight(), 6) and near(Kos.addButton:GetLeft() - Kos.noteBox:GetRight(), 6)
        and near(Kos.list:GetLeft(), w:GetLeft() + 12) and near(Kos.hunt:GetRight(), w:GetRight() - 12)
        and near(Kos.hunt:GetLeft() - Kos.list:GetRight(), 8) and near(Kos.hunt:GetTop(), Kos.list:GetTop())
        and near(Kos.hunt:GetBottom(), Kos.list:GetBottom()) and near(w:GetBottom(), Kos.targetButton:GetBottom() - 12),
        "kos: the boxes, the board, the hunters and the buttons keep the window's margins")
    check(near(rows[1]:GetLeft(), Kos.list:GetLeft() + 12) and near(rows[1]:GetTop(), Kos.list:GetTop() - 12)
        and near(rows[2]:GetLeft() - rows[1]:GetRight(), 10) and near(rows[3]:GetRight(), Kos.list:GetRight() - 12)
        and near(rows[1]:GetBottom() - rows[4]:GetTop(), 10) and near(rows[4]:GetLeft(), rows[1]:GetLeft())
        and near(rows[6]:GetBottom(), Kos.list:GetBottom() + 12) and near(rows[6]:GetRight(), rows[3]:GetRight()),
        "kos: six posters, three across and two down, evenly spaced on the board")
    check(rows[1].head:GetText() == "Wanted" and rows[1].by:GetText() == "by " .. Ambiguate(me, "short") and rows[1].skull:GetTexture() == Kos.ICON
        and rows[1].name.__textColor[1] == Kos.BLOOD[1] and rows[5]:IsShown() and not rows[6]:IsShown(), "kos: a poster says who's wanted, why, and who put it up")
    Kos.nameBox:SetText("Nazgrel Farseer")
    Kos.noteBox:SetText("stole my node")
    STUB.Script(Kos.addButton, "OnClick")
    check(store["nazgrel farseer"] and store["nazgrel farseer"].note == "stole my node" and Kos.nameBox:GetText() == ""
        and Kos.status:GetText() == "Nazgrel Farseer is on the list." and rows[2].name:GetText() == "Nazgrel Farseer", "kos: Add marks whoever's in the boxes")
    STUB.Script(Kos.addButton, "OnClick")
    check(Kos.status:GetText() == "Whose name?", "kos: (and says what's missing)")
    STUB.Script(Kos.targetButton, "OnClick")
    check(Kos.status:GetText() == "Target a player first.", "kos: Add target needs a target")
    STUB.units.target = { first = "Drek", last = "Thar" }
    STUB.Script(Kos.targetButton, "OnClick")
    check(store["drek thar"] and store["drek thar"].name == "Drek Thar", "kos: Add target marks the player we're targeting")
    STUB.units = {}
    local menu
    local realShow = ns.UI.ShowMenu
    ns.UI.ShowMenu = function(_, e) menu = e end
    local realAm = Sync.AmOfficer
    Sync.AmOfficer = function() return false end
    local theirs
    for _, row in ipairs(rows) do if row.item and row.item.id == "rend blackhand" then theirs = row end end
    STUB.Script(theirs, "OnClick", "LeftButton")
    check(#menu == 2 and menu[2].header and menu[2].func == nil and not Kos:Remove(theirs.item) and not store["rend blackhand"].deleted,
        "kos: someone else's mark can't be taken off")
    Sync.AmOfficer = function() return true end
    check(Kos:CanRemove(theirs.item), "kos: (an officer can)")
    Sync.AmOfficer = realAm
    local ours
    for _, row in ipairs(rows) do if row.item and row.item.id == "grom hellscream" then ours = row end end
    STUB.Script(ours, "OnClick", "RightButton")
    ns.UI.ShowMenu = realShow
    check(menu[1].text == "Grom Hellscream" and menu[2].text == "Take off the list", "kos: clicking a mark of ours offers to take it off")
    menu[2].func()
    local still
    for _, row in ipairs(rows) do if row:IsShown() and row.item.id == "grom hellscream" then still = true end end
    check(store["grom hellscream"].deleted and Kos:Find("Grom") == nil and not still
        and Kos.status:GetText() == "Grom Hellscream is off the list.", "kos: and does")
    STUB.printed = {}
    SlashCmdList.POGRAID("kos remove zug")
    SlashCmdList.POGRAID("kos remove Nobody Here")
    check(store["zug"].deleted and printedContains("Zug is off the kill on sight list") and printedContains("Nobody Here isn't on the kill on sight list"),
        "kos: /pog kos remove Name")
    STUB.Script(rows[1], "OnEnter")
    check(GameTooltip.shown and GameTooltip.lines[1] == rows[1].item.name and GameTooltip.lines[#GameTooltip.lines]:find("Marked by", 1, true), "kos: hovering a mark says who marked them")
    STUB.Script(rows[1], "OnLeave")
    for i = 1, 12 do Sync:Apply(def, { id = "filler" .. ("%02d"):format(i), rev = now + 1, by = mate, author = mate, t = now - 9999, name = "Filler" .. ("%02d"):format(i) }, true) end
    Kos:Refresh()
    STUB.Script(Kos.list, "OnMouseWheel", -1)
    check(Kos.list.offset == 3 and rows[1].name:GetText() == "Filler03", "kos: the wheel scrolls a long list")
    for _ = 1, 8 do STUB.Script(Kos.list, "OnMouseWheel", -1) end
    local total = #Kos:List()
    check(total == 17 and Kos.list.offset == 12 and rows[5]:IsShown() and rows[5].name:GetText() == Kos:List()[17].name and not rows[6]:IsShown(),
        "kos: (a row of posters at a time, stopping at the last row)")
    for _ = 1, 8 do STUB.Script(Kos.list, "OnMouseWheel", 1) end
    check(Kos.list.offset == 0, "kos: (and back to the top)")
    local realMax = Kos.MAX
    Kos.MAX = #Kos:List()
    local more, full = Kos:Add("One More", "")
    check(more == nil and full ~= nil and full:find("list is full", 1, true) ~= nil and store["one more"] == nil, "kos: the list has a limit")
    Kos.MAX = realMax
    w:Hide()
    for id in pairs(store) do store[id] = nil end
    Kos.index, Kos.spotted, Kos.told = nil, {}, {}
    Sync.index = nil
    T.notes = {}
    f:Hide()
end

-- 0.18.0: guildies on the world map ---------------------------------------------------------------
do
    local GM, Sync = ns.GuildMap, ns.Sync
    local G = ns.db.guild
    local me = Sync:Me()
    local mate
    for name, p in pairs(G.players) do
        if p.inGuild and name ~= me and p.class and (not mate or name < mate) then mate = name end
    end
    local out, idle = {}, true
    local realSend, realIdle = ns.Comm.Send, ns.Comm.BulkIdle
    ns.Comm.Send = function(text, channel, target, background)
        out[#out + 1] = { text = text, channel = channel, target = target, background = background }
    end
    ns.Comm.BulkIdle = function() return idle end
    local function sentG() return out end

    local place = GM.Decode(GM.Encode({ map = 1453, x = 0.5, y = 0.25, cont = 0, wx = -2500.4, wy = 3250 }))
    check(place and place.map == 1453 and near(place.x, 0.5) and near(place.y, 0.25) and place.cont == 0 and place.wx == -2500 and place.wy == 3250,
        "map: a place survives the trip")
    local bare = GM.Decode(GM.Encode({ map = 7, x = 1, y = 0 }))
    check(bare and bare.map == 7 and bare.x == 1 and bare.cont == nil and GM.Encode({ map = 7, x = 1, y = 0 }) == "1:7:10000:0:::", "map: with or without the world spot")
    check(GM.Decode("0") == false and GM.Decode("hello") == nil and GM.Decode("1:7:10001:0:::") == nil and GM.Decode("2:7:1:1:::") == nil
        and GM.Decode(("1"):rep(90)) == nil, "map: anything else is ignored")

    check(ns.db.settings.guildMap == true and GM:On(), "map: on by default")
    STUB.currentMap, STUB.pos = 1453, { x = 0.5, y = 0.25 }
    GM.sent, GM.sentAt, GM.last = nil, nil, nil
    STUB.sent = {}
    GM:Tick()
    local g = sentG()
    check(#g == 1 and g[1].channel == "GUILD" and g[1].target == nil and g[1].background == true
        and g[1].text == "G1:1453:5000:2500:0:2500:3250", "map: we tell the guild where we are, behind everything else")
    STUB.pos = { x = 0.6, y = 0.25 }
    GM:Tick()
    check(#sentG() == 1, "map: not again straight away, even on the move")
    GM.sentAt = GetTime() - GM.MIN_GAP
    GM:Tick()
    g = sentG()
    check(#g == 2 and g[2].text == "G1:1453:6000:2500:0:2600:3250", "map: again once we've moved and a little time has passed")
    GM.sentAt = GetTime() - GM.MIN_GAP
    STUB.pos = { x = 0.601, y = 0.25 }
    GM:Tick()
    check(#sentG() == 2, "map: standing still says nothing")
    GM.sentAt = GetTime() - GM.BEAT
    GM:Tick()
    check(#sentG() == 3, "map: except once in a while, so newcomers find us")
    idle = false
    GM.sentAt = GetTime() - GM.BEAT
    GM:Tick()
    check(#sentG() == 3, "map: nothing joins a queue that's busy with sync")
    idle = true
    GM.sentAt = GetTime() - 1
    local realInstance = STUB.instance
    STUB.instance = { "The Deadmines", "party" }
    GM:Tick()
    GM:Tick()
    g = sentG()
    check(#g == 4 and g[4].text == "G0", "map: inside a dungeon we say we're gone, once")
    STUB.instance = realInstance
    GM.sentAt = GetTime() - GM.MIN_GAP
    GM:Tick()
    check(#sentG() == 5, "map: and where we are again when we're out")
    STUB.printed = {}
    SlashCmdList.POGRAID("map")
    g = sentG()
    check(not GM:On() and #g == 6 and g[6].text == "G0" and printedContains("Guildies on the map: off"), "map: /pog map turns it off and tells the guild we're gone")
    GM.sentAt = GetTime() - GM.BEAT
    GM:Tick()
    check(#sentG() == 6, "map: off means nothing is sent")
    GM.sentAt = GetTime()
    SlashCmdList.POGRAID("map")
    GM:Tick()
    check(GM:On() and #sentG() == 7 and printedContains("Guildies on the map: on"), "map: on again, and we say where we are at once")
    STUB.pos = nil
    ns.Comm.Send, ns.Comm.BulkIdle = realSend, realIdle

    -- hearing the others
    GM.where = {}
    local wire = "G1:1453:5000:2500:0:2500:3250"
    STUB.Fire("CHAT_MSG_ADDON", "PogRaid", wire, "WHISPER", mate)
    STUB.Fire("CHAT_MSG_ADDON", "PogRaid", wire, "GUILD", STUB.player)
    STUB.Fire("CHAT_MSG_ADDON", "PogRaid", "Gnonsense", "GUILD", mate)
    check(next(GM.where) == nil, "map: only a guild message from someone else, that makes sense, counts")
    STUB.Fire("CHAT_MSG_ADDON", "PogRaid", wire, "GUILD", mate)
    check(GM.where[mate] and GM.where[mate].map == 1453 and GM.where[mate].at == GetTime(), "map: a guildie's place is noted")

    -- the dots
    local canvas = CreateFrame("Frame", nil, UIParent)
    canvas:SetSize(1000, 600)
    canvas:SetPoint("TOPLEFT", 100, -50)
    local shownMap = 1453
    WorldMapFrame = CreateFrame("Frame", nil, UIParent)
    WorldMapFrame.GetCanvas = function() return canvas end
    WorldMapFrame.GetMapID = function() return shownMap end
    WorldMapFrame:Show()
    local realOnline = ns.Roster.online[mate]
    ns.Roster.online[mate] = true
    check(GM:Refresh() == 1, "map: one dot for the one guildie we've heard from")
    local pin = GM.pins[1]
    local px, py = pin:GetCenter()
    local c = RAID_CLASS_COLORS[G.players[mate].class]
    check(pin:IsShown() and near(px, canvas:GetLeft() + 500) and near(py, canvas:GetTop() - 150) and pin:GetScale() == 1
        and near(pin.dot.__vertex[1], c.r) and near(pin.dot.__vertex[3], c.b) and pin:GetFrameLevel() > canvas:GetFrameLevel() + 2000,
        "map: in their class colour, where they are on their own zone's map")
    shownMap = 13
    GM:Refresh()
    px, py = pin:GetCenter()
    check(pin:IsShown() and near(px, canvas:GetLeft() + 250) and near(py, canvas:GetTop() - 195), "map: and in the right place on the continent's map")
    shownMap = 2001
    check(GM:Refresh() == 0 and not pin:IsShown(), "map: no dot on a map they aren't on")
    shownMap = 13
    canvas.GetEffectiveScale = function() return 2 end
    GM:Refresh()
    check(pin:IsShown() and pin:GetScale() == 0.5, "map: dots keep their size when the map is zoomed")
    canvas.GetEffectiveScale = nil
    STUB.Script(pin, "OnEnter")
    check(GameTooltip.shown and GameTooltip.lines[1] == Ambiguate(mate, "short") and GameTooltip.lines[#GameTooltip.lines] == "Stormwind City",
        "map: hovering a dot says who and which zone")
    GM.where[mate].at = GetTime() - 130
    STUB.Script(pin, "OnEnter")
    check(GameTooltip.lines[#GameTooltip.lines] == "2m ago", "map: and how old the news is, once it's a minute old")
    STUB.Script(pin, "OnLeave")
    GM.where[mate].at = GetTime()
    STUB.party, STUB.inParty = { mate }, { [mate] = true }
    check(GM:Refresh() == 0, "map: group members are left to the game's own dots")
    STUB.party, STUB.inParty = nil, nil
    ns.db.settings.guildMap = false
    check(GM:Refresh() == 0, "map: no dots when it's off")
    ns.db.settings.guildMap = true
    ns.Roster.online[mate] = nil
    GM.where[mate].at = GetTime() - GM.OFFLINE - 1
    check(GM:Refresh() == 0 and GM.where[mate] == nil, "map: someone who logged off loses their dot soon after")
    ns.Roster.online[mate] = true
    STUB.Fire("CHAT_MSG_ADDON", "PogRaid", wire, "GUILD", mate)
    GM.where[mate].at = GetTime() - GM.STALE + 1
    check(GM:Refresh() == 1, "map: a quiet guildie keeps their dot for a while")
    GM.where[mate].at = GetTime() - GM.STALE - 1
    check(GM:Refresh() == 0 and GM.where[mate] == nil, "map: and loses it after that")
    STUB.Fire("CHAT_MSG_ADDON", "PogRaid", wire, "GUILD", mate)
    STUB.Fire("CHAT_MSG_ADDON", "PogRaid", "G0", "GUILD", mate)
    check(GM.where[mate] == nil, "map: a guildie who says they're gone is taken off")
    WorldMapFrame:Hide()
    STUB.Fire("CHAT_MSG_ADDON", "PogRaid", wire, "GUILD", mate)
    check(GM:Refresh() == 0, "map: nothing is drawn while the map is closed")
    ns.Roster.online[mate] = realOnline
    WorldMapFrame = nil
    GM.where, GM.sent, GM.sentAt, GM.last = {}, nil, nil, nil
    STUB.sent = {}
end

-- 0.18.0: updated and reloaded without a restart (the two new files aren't loaded yet) ---------------
do
    local realKos, realMap = ns.Kos, ns.GuildMap
    ns.Kos, ns.GuildMap = nil, nil
    local menu
    local realShow = ns.UI.ShowMenu
    ns.UI.ShowMenu = function(_, e) menu = e end
    STUB.Script(ns.MinimapButton.button, "OnClick", "RightButton")
    ns.UI.ShowMenu = realShow
    check(menu and #menu == 3 and menu[2].text == "Settings" and menu[3].text == "Hide minimap button", "update: the minimap menu works before the restart")
    STUB.printed = {}
    SlashCmdList.POGRAID("kos Grom Hellscream")
    SlashCmdList.POGRAID("map")
    SlashCmdList.POGRAID("reset")
    check(#STUB.printed == 3 and STUB.printed[1]:find("Restart the game", 1, true) and STUB.printed[2]:find("Restart the game", 1, true)
        and STUB.printed[3]:find("window positions reset", 1, true), "update: /pog kos and /pog map say to restart, and /pog reset still works")
    ns.Kos, ns.GuildMap = realKos, realMap
    STUB.printed = {}
    SlashCmdList.POGRAID("kos")
    SlashCmdList.POGRAID("reset")
    check(ns.Kos.frame:IsShown() and printedContains("window positions reset"), "kos: /pog reset puts its window back too")
    ns.Kos.frame:Hide()
end

-- 0.18.0: kills of marked players, and the hunters list ------------------------------------------
do
    local Kos, Sync, T = ns.Kos, ns.Sync, ns.GroupToast
    local G = ns.db.guild
    local me = Sync:Me()
    local mate, other
    for name, p in pairs(G.players) do
        if p.inGuild and name ~= me and (not mate or name < mate) then mate = name end
    end
    for name, p in pairs(G.players) do
        if p.inGuild and name ~= me and name ~= mate and (not other or name < other) then other = name end
    end
    local now = ns.Now()
    local store, kills = Sync:Store("kos"), Sync:Store("koskills")
    for id in pairs(store) do store[id] = nil end
    for id in pairs(kills) do kills[id] = nil end
    Kos.index, Kos.spotted, Kos.told, Kos.guids, Kos.killed, Kos.seenKills = nil, {}, {}, {}, {}, {}
    T.notes = {}
    if T.frame then T.frame:Hide() end
    local def, kdef = Sync.collections.kos, Sync.collections.koskills
    Sync:Apply(def, { id = "rend blackhand", rev = now + 1, by = mate, author = mate, t = now - 9999, name = "Rend Blackhand" })
    Sync:Apply(def, { id = "old one", rev = now + 1, by = mate, author = mate, t = now - 9999, name = "Old One" })
    Kos:Add("Grom Hellscream", "")
    local myGuid = UnitGUID("player")

    -- we come across Rend (alerts off: still noted), then he dies to us
    ns.db.settings.kosAlerts = false
    STUB.units.target = { first = "Rend", last = "Blackhand", guid = "Player-1-REND" }
    STUB.Fire("PLAYER_TARGET_CHANGED")
    ns.db.settings.kosAlerts = true
    check(Kos.guids["Player-1-REND"] == "rend blackhand", "kills: a marked player we come across is remembered, alerts or not")
    STUB.printed, STUB.sounds = {}, {}
    STUB.Fire("PARTY_KILL", myGuid, "Player-1-REND")
    local mine = kills[me]
    check(Kos:Kills() == 1 and mine and mine.n == 1 and mine.last == "Rend Blackhand" and mine.author == me
        and printedContains("you got Rend Blackhand. That's 1.") and STUB.sounds[1] == SOUNDKIT.IG_QUEST_LIST_COMPLETE,
        "kills: killing someone a guildie marked counts")
    check(not (T.frame and T.frame:IsShown()), "kills: no pop-up for a kill of our own")
    STUB.Fire("PARTY_KILL", myGuid, "Player-1-REND")
    check(Kos:Kills() == 1, "kills: the same player doesn't count again straight away")
    Kos.killed["rend blackhand"] = GetTime() - Kos.KILL_EVERY
    STUB.Fire("PARTY_KILL", myGuid, "Player-1-REND")
    check(Kos:Kills() == 2 and printedContains("That's 2."), "kills: but does a few minutes later")
    -- one we never laid eyes on: the game says whose GUID it is
    STUB.guids["Player-1-OLD"] = "Old One"
    STUB.guids["Player-1-NOBODY"] = "Nobody Special"
    STUB.Fire("PARTY_KILL", myGuid, "Player-1-OLD")
    STUB.Fire("PARTY_KILL", myGuid, "Player-1-NOBODY")
    STUB.Fire("PARTY_KILL", myGuid, "Creature-0-1-2-3")
    check(Kos:Kills() == 3 and kills[me].last == "Old One", "kills: a kill is matched by name when we hadn't seen them, and nobody else counts")
    -- the same first name isn't the same player: no kill for another surname, nor for a first name alone
    STUB.guids["Player-1-RENDOTHER"] = "Rend Other"
    STUB.guids["Player-1-RENDBARE"] = "Rend"
    Kos.killed = {}
    STUB.Fire("PARTY_KILL", myGuid, "Player-1-RENDOTHER")
    STUB.Fire("PARTY_KILL", myGuid, "Player-1-RENDBARE")
    check(Kos:Kills() == 3, "kills: someone with the same first name and another surname doesn't count")
    STUB.units.target = { first = "Rend", last = "Other", guid = "Player-1-RENDOTHER" }
    STUB.Fire("PLAYER_TARGET_CHANGED")
    STUB.Fire("PARTY_KILL", myGuid, "Player-1-RENDOTHER")
    check(Kos:Kills() == 3 and Kos.guids["Player-1-RENDOTHER"] == nil, "kills: (nor after we target them)")
    -- a nameplate that gives only a first name is a guess: called out, but no kill until the whole name fits
    STUB.units.nameplate8 = { first = "Rend", guid = "Player-1-RENDPLATE" }
    STUB.Fire("NAME_PLATE_UNIT_ADDED", "nameplate8")
    STUB.Fire("PARTY_KILL", myGuid, "Player-1-RENDPLATE")
    check(Kos:Kills() == 3 and Kos.guids["Player-1-RENDPLATE"] == nil, "kills: a first name alone on a nameplate earns no kill")
    STUB.units.nameplate8 = { first = "Rend", last = "Blackhand", guid = "Player-1-RENDPLATE" }
    STUB.Fire("NAME_PLATE_UNIT_ADDED", "nameplate8")
    check(Kos.guids["Player-1-RENDPLATE"] == "rend blackhand", "kills: (their whole name does)")
    STUB.units.nameplate8 = { first = "Rend", guid = "Player-1-RENDPLATE" }
    STUB.Fire("NAME_PLATE_UNIT_ADDED", "nameplate8")
    check(Kos.guids["Player-1-RENDPLATE"] == "rend blackhand", "kills: (and a later look without the surname doesn't take that back)")
    STUB.units.nameplate8 = { first = "Rend", last = "Other", guid = "Player-1-RENDPLATE" }
    STUB.Fire("NAME_PLATE_UNIT_ADDED", "nameplate8")
    check(Kos.guids["Player-1-RENDPLATE"] == nil, "kills: (a closer look that shows another surname takes it back)")
    STUB.units.nameplate8, STUB.units.target = nil, nil
    Kos.guids["Player-1-RENDPLATE"] = nil
    Kos.killed = {}
    -- our own marks don't count, nor ones taken off the list
    STUB.guids["Player-1-GROM"] = "Grom Hellscream"
    STUB.Fire("PARTY_KILL", myGuid, "Player-1-GROM")
    check(Kos:Kills() == 3, "kills: someone we marked ourselves doesn't count")
    Sync:Apply(def, { id = "rend blackhand", rev = now + 9, by = mate, author = mate, t = now - 9999, name = "Rend Blackhand", deleted = true })
    Kos.killed = {}
    STUB.Fire("PARTY_KILL", myGuid, "Player-1-REND")
    check(Kos:Kills() == 3, "kills: nor someone who's been taken off the list")
    STUB.units = {}

    -- what other addons would accept
    check(not Sync:Apply(kdef, { id = mate, rev = now + 1, by = me, author = mate, t = now, n = 99 }), "kills: nobody writes someone else's tally")
    check(not Sync:Apply(kdef, { id = mate, rev = now + 1, by = mate, author = mate, t = now, n = -1 })
        and not Sync:Apply(kdef, { id = mate, rev = now + 1, by = mate, author = mate, t = now, n = 1.5 })
        and not Sync:Apply(kdef, { id = mate, rev = now + 1, by = mate, author = mate, t = now, n = 1, last = ("x"):rep(41) }), "kills: a tally is a whole number, with a name that fits")

    -- a guildie's kill: a pop-up, once per kill, fresh ones only
    T.notes = {}
    if T.frame then T.frame:Hide() end
    check(Sync:Apply(kdef, { id = mate, rev = now + 1, by = mate, author = mate, t = now, n = 5, last = "Old One" }), "kills: a guildie's tally is taken")
    local f = T.frame
    check(f and f:IsShown() and f.text:GetText():find(" got ", 1, true) and f.text:GetText():find("Old One", 1, true) and f.sub:GetText() == "Kill on sight",
        "kills: a pop-up when a guildie kills someone on the list")
    f:Hide()
    Sync:Apply(kdef, { id = mate, rev = now + 2, by = mate, author = mate, t = now, n = 5, last = "Old One" })
    check(not f:IsShown() and #T.notes == 0, "kills: (once per kill)")
    Sync:Apply(kdef, { id = other, rev = now + 1, by = other, author = other, t = now - Kos.FRESH - 5, n = 3, last = "Old One" })
    check(not f:IsShown() and #T.notes == 0, "kills: an old tally arrives quietly")
    ns.db.settings.kosAlerts = false
    Sync:Apply(kdef, { id = mate, rev = now + 3, by = mate, author = mate, t = now, n = 6, last = "Old One" })
    check(not f:IsShown() and #T.notes == 0, "kills: no pop-up with alerts off")
    ns.db.settings.kosAlerts = true

    -- the hunters list
    local h = Kos:Hunters()
    check(#h == 3 and h[1].name == mate and h[1].n == 6 and h[2].n == 3 and h[3].n == 3 and h[2].name < h[3].name, "kills: hunters are listed most kills first")
    Kos:Open()
    local hr = Kos.hunt.rows
    check(hr[1].name:GetText():find("1. ", 1, true) == 1 and hr[1].name:GetText():find(Ambiguate(mate, "short"), 1, true) and hr[1].n:GetText() == "6"
        and hr[3]:IsShown() and not hr[4]:IsShown() and not Kos.hunt.empty:IsShown() and #hr == Kos.layout.HUNTERS, "kills: and shown beside the board")
    kills[other].n = 0
    check(#Kos:Hunters() == 2, "kills: a hunter with no kills isn't listed")
    for id in pairs(kills) do kills[id] = nil end
    Kos:Refresh()
    check(not hr[1]:IsShown() and Kos.hunt.empty:IsShown(), "kills: with nobody on it the list says how to get there")
    Kos.frame:Hide()
    for id in pairs(store) do store[id] = nil end
    Kos.index, Kos.spotted, Kos.told, Kos.guids, Kos.killed, Kos.seenKills = nil, {}, {}, {}, {}, {}
    STUB.guids = {}
    Sync.index = nil
    T.notes = {}
    f:Hide()
end

-- 0.18.0: OneForAll's guild map beside ours, and the Settings tick ---------------------------------
do
    local GM, Sync, Settings = ns.GuildMap, ns.Sync, ns.Settings
    local G = ns.db.guild
    local me = Sync:Me()
    local mate
    for name, p in pairs(G.players) do
        if p.inGuild and name ~= me and p.class and (not mate or name < mate) then mate = name end
    end
    local canvas = CreateFrame("Frame", nil, UIParent)
    canvas:SetSize(1000, 600)
    canvas:SetPoint("TOPLEFT", 100, -50)
    WorldMapFrame = CreateFrame("Frame", nil, UIParent)
    WorldMapFrame.GetCanvas = function() return canvas end
    WorldMapFrame.GetMapID = function() return 1453 end
    WorldMapFrame:Show()
    local realOnline = ns.Roster.online[mate]
    ns.Roster.online[mate] = true
    GM.where, GM.theirs = {}, {}
    STUB.Fire("CHAT_MSG_ADDON", "PogRaid", "G1:1453:5000:2500:0:2500:3250", "GUILD", mate)
    local ofa = "P\t1453\t5000\t2500\tMAGE\t60\tabc123"
    STUB.Fire("CHAT_MSG_ADDON", "OFAGuildPos", ofa, "GUILD", mate)
    check(GM.theirs[mate] == GetTime() and not GM:OtherOn() and GM:Refresh() == 1, "ofa: without OneForAll here our dot is drawn, whatever its messages say")
    STUB.addons.OneForAll = true
    check(GM:OtherOn() and GM:Refresh() == 0, "ofa: a guildie OneForAll is showing gets no second dot from us")
    OneForAllDB = { qol = { guildMap = false } }
    check(not GM:OtherOn() and GM:Refresh() == 1, "ofa: OneForAll's guild map switched off here: the dot is ours again")
    OneForAllDB = { qol = {} }
    check(GM:OtherOn() and GM:Refresh() == 0, "ofa: (its switch is on unless turned off)")
    STUB.Fire("CHAT_MSG_ADDON", "OFAGuildPos", "X", "GUILD", mate)
    check(GM.theirs[mate] == nil and GM:Refresh() == 1, "ofa: they stop sharing through OneForAll: our dot comes back")
    STUB.Fire("CHAT_MSG_ADDON", "OFAGuildPos", ofa, "GUILD", mate)
    STUB.Fire("CHAT_MSG_ADDON", "OFAGuildPos", "I\tdeadmines\tMAGE\t60\tabc123", "GUILD", mate)
    check(GM.theirs[mate] == nil, "ofa: (or go into a dungeon)")
    STUB.Fire("CHAT_MSG_ADDON", "OFAGuildPos", ofa, "WHISPER", mate)
    STUB.Fire("CHAT_MSG_ADDON", "OFAGuildPos", "Q", "GUILD", mate)
    STUB.Fire("CHAT_MSG_ADDON", "SomethingElse", ofa, "GUILD", mate)
    check(GM.theirs[mate] == nil, "ofa: only its places on the guild channel count")
    STUB.Fire("CHAT_MSG_ADDON", "OFAGuildPos", ofa, "GUILD", mate)
    GM.theirs[mate] = GetTime() - GM.OTHER_FORGET - 1
    check(GM:Refresh() == 1 and GM.theirs[mate] == nil, "ofa: OneForAll drops a quiet dot after three minutes, and then ours shows")
    STUB.sent = {}
    STUB.Fire("CHAT_MSG_ADDON", "OFAGuildPos", ofa, "GUILD", mate)
    local onTheirs = 0
    for _, m in ipairs(STUB.sent) do if m.prefix ~= "PogRaid" then onTheirs = onTheirs + 1 end end
    check(onTheirs == 0, "ofa: we never send on OneForAll's channel")
    STUB.addons.OneForAll, OneForAllDB = nil, nil
    GM.theirs = {}

    -- the tick in Settings
    SlashCmdList.POGRAID("settings")
    local tick
    for _, c in ipairs(Settings.checks) do
        if c.label:GetText() == "Share location on the guild map" then tick = c end
    end
    check(tick and tick.checked and #Settings.checks == 11, "settings: a tick for sharing your location, on by default")
    local sent = {}
    local realSend = ns.Comm.Send
    ns.Comm.Send = function(text) sent[#sent + 1] = text end
    GM.sent = "1:1453:5000:2500:0:2500:3250"
    STUB.Script(tick, "OnClick")
    check(not tick.checked and ns.db.settings.guildMap == false and not GM:On() and sent[1] == "G0" and GM:Refresh() == 0,
        "settings: unticking stops the sharing, tells the guild we're gone and hides the dots")
    STUB.printed = {}
    SlashCmdList.POGRAID("map")
    check(GM:On() and tick.checked, "settings: the tick follows /pog map")
    ns.Comm.Send = realSend
    STUB.Script(tick, "OnEnter")
    check(GameTooltip.shown and GameTooltip.lines[1] == "Share location on the guild map" and GameTooltip.lines[2]:find("nobody sees you", 1, true),
        "settings: hovering the tick says what it does")
    STUB.Script(tick, "OnLeave")
    local gen, off = Settings.general, Settings.officers
    local last = Settings.checks[11]
    check(near(Settings.checks[2]:GetTop(), Settings.checks[1]:GetTop() - 21) and near(last:GetTop(), Settings.checks[1]:GetTop() - 210)
        and Settings.themeBtn:GetTop() <= last:GetBottom() + 1 and Settings.themeBtn:GetBottom() >= gen:GetBottom() + 12
        and off.ranks[10]:GetBottom() >= off:GetBottom() + 8 and near(off:GetTop(), gen:GetBottom() - 8),
        "settings: eleven ticks, the theme and ten officer ranks all fit their cards")
    ns.Roster.online[mate] = realOnline
    WorldMapFrame:Hide()
    WorldMapFrame = nil
    GM.where, GM.sent, GM.sentAt, GM.last = {}, nil, nil, nil
    STUB.sent = {}
    ns.Editor:ShowTab("home")
end

-- 0.18.1: no angle brackets on a mark, and a mark can be a guild ----------------------------------
do
    local Kos, Sync, T = ns.Kos, ns.Sync, ns.GroupToast
    local me = Sync:Me()
    local mate
    for name, p in pairs(ns.db.guild.players) do
        if p.inGuild and name ~= me and (not mate or name < mate) then mate = name end
    end
    local now = ns.Now()
    local store = Sync:Store("kos")
    for id in pairs(store) do store[id] = nil end
    Kos.index, Kos.spotted, Kos.told, Kos.guids = nil, {}, {}, {}
    T.notes = {}
    if T.frame then T.frame:Hide() end
    check(Kos.Show("<Kraken Skulls>") == "Kraken Skulls" and Kos.Show("Grom") == "Grom", "brackets: a name is shown without angle brackets")
    -- a mark made on 0.18.0 with the brackets typed in
    check(Sync:Apply(Sync.collections.kos, { id = "<kraken skulls>", rev = now + 1, by = mate, author = mate, t = now - 9999, name = "<Kraken Skulls>", note = "camped us in tanaris" }),
        "brackets: an old mark with brackets is still taken")
    Kos:Open()
    local row = Kos.list.rows[1]
    check(row.name:GetText() == "Kraken Skulls", "brackets: the poster shows the name without them")
    STUB.Script(row, "OnEnter")
    check(GameTooltip.lines[1] == "Kraken Skulls", "brackets: and so does its tooltip")
    STUB.Script(row, "OnLeave")
    check(Kos:Find("Kraken Skulls") == store["<kraken skulls>"] and select(2, Kos:Add("kraken skulls", "")):find("already on the list", 1, true),
        "brackets: it's found, and not marked twice, by the plain name")
    local rec = Kos:Add("  <Bloodsail Bullies> ", "gank squad")
    check(rec and rec.id == "bloodsail bullies" and rec.name == "Bloodsail Bullies", "brackets: a new mark is stored without them")
    -- a guild's mark: anyone in that guild is called out, by name
    STUB.printed = {}
    STUB.units.target = { first = "Zug", last = "Zugson", guild = "Kraken Skulls", guid = "Player-1-ZUG" }
    STUB.Fire("PLAYER_TARGET_CHANGED")
    check(printedContains("Kill on sight:|r Kraken Skulls (Zug: camped us in tanaris)") and Kos.guids["Player-1-ZUG"] == "<kraken skulls>",
        "guild mark: a member of a marked guild is called out, with who it is")
    T.frame:Hide()
    STUB.printed = {}
    STUB.units.target = { first = "Nob", last = "Ody", guild = "Nice People" }
    STUB.Fire("PLAYER_TARGET_CHANGED")
    STUB.units.target = { first = "Kraken", last = "Skulls" }
    Kos.spotted = {}
    STUB.Fire("PLAYER_TARGET_CHANGED")
    check(#STUB.printed == 1 and printedContains("Kill on sight:|r Kraken Skulls (camped us in tanaris)"),
        "guild mark: other guilds are left alone, and a player of that very name still matches")
    STUB.units = {}
    Kos.frame:Hide()
    for id in pairs(store) do store[id] = nil end
    Kos.index, Kos.spotted, Kos.told, Kos.guids = nil, {}, {}, {}
    Sync.index = nil
    T.notes = {}
    if T.frame then T.frame:Hide() end
end

-- 0.18.1: our map dots are the size and look of OneForAll's ---------------------------------------
do
    local GM, Sync = ns.GuildMap, ns.Sync
    local G = ns.db.guild
    local me = Sync:Me()
    local mate
    for name, p in pairs(G.players) do
        if p.inGuild and name ~= me and p.class and (not mate or name < mate) then mate = name end
    end
    local canvas = CreateFrame("Frame", nil, UIParent)
    canvas:SetSize(1000, 600)
    canvas:SetPoint("TOPLEFT", 100, -50)
    local shownMap = 1453
    WorldMapFrame = CreateFrame("Frame", nil, UIParent)
    WorldMapFrame.GetCanvas = function() return canvas end
    WorldMapFrame.GetMapID = function() return shownMap end
    WorldMapFrame:Show()
    local realOnline = ns.Roster.online[mate]
    ns.Roster.online[mate] = true
    STUB.mapTypes = { [13] = 2, [947] = 1 }
    STUB.world[947] = { cont = 0, ox = -50000, oy = -50000, size = 100000 }
    GM.where, GM.theirs = {}, {}
    STUB.Fire("CHAT_MSG_ADDON", "PogRaid", "G1:1453:5000:2500:0:2500:3250", "GUILD", mate)
    local old = GM.pins
    GM.pins = {}
    GM:Refresh()
    local pin = GM.pins[1]
    check(pin:GetWidth() == 14 and pin:GetHeight() == 14 and pin.edge and pin.dot:GetTexture() == GM.DISC, "dots: 14 across on a zone map (our own disc where the game's blip is missing)")
    shownMap = 13
    GM:Refresh()
    check(pin:IsShown() and pin:GetWidth() == 10 and pin:GetHeight() == 10, "dots: 10 across on a continent")
    shownMap = 947
    GM:Refresh()
    check(pin:IsShown() and pin:GetWidth() == 10, "dots: and on the whole world")
    shownMap = 1453
    GM:Refresh()
    check(pin:GetWidth() == 14, "dots: back to 14 on a zone")
    -- the map's own zoom figure, as OneForAll reads it
    local zoom = 2
    WorldMapFrame.ScrollContainer = { GetCanvasScale = function() return zoom end }
    GM:Refresh()
    check(pin:GetScale() == 0.5, "dots: sized against the map's canvas scale")
    zoom = 0
    GM:Refresh()
    check(pin:GetScale() == 10, "dots: (a nonsense scale is capped)")
    WorldMapFrame.ScrollContainer = nil
    -- with the game's party blip
    local realTexture = C_Texture
    C_Texture = { GetAtlasInfo = function(name) return name == "PlayerPartyBlip" and {} or nil end }
    GM.pins = {}
    GM:Refresh()
    pin = GM.pins[1]
    local c = RAID_CLASS_COLORS[G.players[mate].class]
    check(pin.dot.__atlas == "PlayerPartyBlip" and pin.edge == nil and near(pin.dot.__vertex[1], c.r) and near(pin.dot.__vertex[2], c.g)
        and pin.dot:GetWidth() == 14, "dots: the game's party blip in the class colour, filling the dot")
    C_Texture = realTexture
    GM.pins = old
    ns.Roster.online[mate] = realOnline
    STUB.mapTypes, STUB.world[947] = nil, nil
    WorldMapFrame:Hide()
    WorldMapFrame = nil
    GM.where = {}
end

-- 0.19.0: Motherlode's cart, cave-ins, classes, more upgrades and flatter aim -----------------------
do
    local Lode, Games = ns.Lode, ns.Games
    local Run = Lode.Run
    local W, H, STEP = Lode.W, Lode.H, Lode.STEP
    local function peg(x, y, kind) return { x = x, y = y, kind = kind or "ore", hits = 0 } end
    local function fly(r)
        local n = 0
        while r.state == "flying" and n < 20000 do r:Tick(STEP) n = n + 1 end
    end
    local function has(events, kind, why)
        for _, e in ipairs(events) do
            if e.kind == kind and (why == nil or e.why == why) then return e end
        end
    end

    -- aiming: nearly flat, and no peg above the flattest shot
    check(near(Lode.MAX_AIM, math.rad(88)), "lode aim: the mortar swings to 88 degrees")
    local low = true
    for seed = 1, 40 do
        for _, q in ipairs(Lode.Board(Lode.Rng(seed))) do
            if q.y < Lode.Ceiling(q.x) - 1e-6 then low = false end
        end
    end
    check(low and Lode.Ceiling(36) > 101 and Lode.Ceiling(W - 36) > 101 and Lode.Ceiling(W / 2) < 60,
        "lode aim: no peg sits higher than the flattest shot reaches (the top corners come down)")
    do
        -- a peg in the very corner of the top row, as low as the rule puts it, is hit by a flat shot
        local r = Run.New(11)
        local corner = peg(36, Lode.Ceiling(36))
        r.pegs = { corner }
        local hit = false
        for i = 0, 40 do
            local t = Run.New(11)
            local c = peg(36, Lode.Ceiling(36))
            t.pegs = { c }
            t:Fire(-Lode.MAX_AIM + i * math.rad(0.25))
            while t.state == "flying" and not c.lit and t.shotTime < 0.7 do t:Tick(STEP) end
            if c.lit then hit = true end
        end
        check(hit, "lode aim: a peg in the top corner can be hit straight from the mortar")
    end

    -- the bucket ("cart" in the code): 0.20.0, it slides all the time and gives back every bomb that lands in it
    do
        local r = Run.New(11)
        check(r.cart.x == W / 2 and r:CartWidth() == Lode.CART_W, "lode bucket: starts in the middle of the bottom")
        r.landed = {}
        local bombs = r.bombs
        r:Land({ x = W / 2 + Lode.CART_W / 2 - 1, y = H, ore = 7 })
        check(r.bombs == bombs + 1 and r.landed[1].caught == true and r.ore == 7 and has(r.events, "bomb", "cart")
            and has(r.events, "land").caught == true, "lode bucket: a bomb that lands in it comes back, and its ore still counts")
        r:Land({ x = W / 2 + Lode.CART_W / 2 + 1, y = H, ore = 7 })
        check(r.bombs == bombs + 1 and r.landed[2].caught == false and r.ore == 14, "lode bucket: one that misses it doesn't")
        r:Land({ x = W / 2, y = 200, ore = 0 }, true)
        check(r.bombs == bombs + 1 and r.landed[3].caught == false, "lode bucket: nor one that never came down")
        r:Land({ x = W / 2, y = H, ore = 5 })
        check(r.bombs == bombs + 1 and r.landed[4].caught == false and r.ore == 19, "lode bucket: one bomb back a shot: a second in it only banks its ore")
        r.pegs = {}
        r:Fire(0)
        check(r.given == nil, "lode bucket: (the next shot can be caught again)")
        r.state, r.balls = "aim", {}
        r.cart = { x = W / 2, dir = 1 }
        r.bombs = bombs + 1
        -- as often as you land in it (it was three a floor)
        for _ = 1, 6 do
            r.given = nil
            r:Land({ x = W / 2, y = H, ore = 0 })
        end
        check(r.bombs == bombs + 7 and r.landed[#r.landed].caught == true and r.CatchesLeft == nil and Lode.CATCHES == nil,
            "lode bucket: every shot that lands in it comes back, with no limit a floor")
        r.landed = {}
        -- back and forth
        r.balls = {}
        r:MoveCart(1)
        check(near(r.cart.x, W / 2 + Lode.CART_SPEED), "lode bucket: it moves at its speed")
        for _ = 1, 100 do r:MoveCart(0.01) end
        check(r.cart.x <= W - Lode.CART_W / 2 + 1e-6 and r.cart.dir == -1, "lode bucket: turns round at the wall")
        for _ = 1, 300 do r:MoveCart(0.01) end
        check(r.cart.x >= Lode.CART_W / 2 - 1e-6 and r.cart.dir == 1, "lode bucket: and at the other")
        -- all the time: while you aim, and during the shot
        local still = Run.New(11)
        still.pegs = {}
        local x0 = still.cart.x
        still:Idle(0.01)
        check(near(still.cart.x, x0 + Lode.CART_SPEED * 0.01), "lode bucket: it moves while you aim")
        still:Idle(5)
        check(near(still.cart.x, x0 + Lode.CART_SPEED * 0.06), "lode bucket: (a long frame moves it a twentieth of a second at most)")
        local x1 = still.cart.x
        still:Fire(0)
        still:Tick(STEP)
        check(near(still.cart.x, x1 + Lode.CART_SPEED * STEP), "lode bucket: and while the bomb is in the air")
        still:Idle(0.01)
        check(near(still.cart.x, x1 + Lode.CART_SPEED * STEP), "lode bucket: (the shot moves it then, not the aiming)")
        local keep = still.cart
        still:NextFloor()
        check(still.cart == keep, "lode bucket: it carries on from where it was on the next floor")
        r.upgrades.cart = 2
        check(r:CartWidth() == Lode.CART_W * 1.5, "lode bucket: Entrapment makes it wider")
        check(Run.New(11).PocketMult == nil and Lode.POCKETS == nil and Lode.Spell(nil, "loaded") == nil and Run.Magnet == nil
            and Lode.Spell(nil, "magnet") == nil, "lode bucket: the pockets, Loaded Pockets and the Lodestone are gone")
    end

    -- cave-ins: never a floor that can't be finished with bombs in hand
    do
        local r = Run.New(11)
        local only = peg(W / 2, 300)
        r.pegs = { only }
        check(r:Potential() == 10, "lode cave-in: what's left on the board is added up")
        r.pegs[2] = peg(100, 300, "gold")
        check(r:Potential() == 60, "lode cave-in: (gold at its own worth)")
        r.pegs[2] = nil
        r:Fire(0)
        fly(r)
        check(r.state == "aim" and r.ore == 10 and r.bombs == Lode.BOMBS - 1 and #r.pegs == Lode.PEGS and r.caveins == 1 and not r.pegs[1].gone
            and has(r.events, "cavein"), "lode cave-in: a board that can't make the quota is replaced; ore and bombs stay")
        -- half the board still standing: not yet, even if it can't make the quota
        local half = Run.New(11)
        half.pegs = { peg(W / 2, 300) }
        for i = 1, 30 do half.pegs[#half.pegs + 1] = peg(20 + i * 5, 500) end
        half.quota = 100000
        half:Fire(0)
        fly(half)
        check(half.state == "aim" and half.caveins == nil and half:PegsLeft() == 30 and not half:Spent(), "lode cave-in: not while more than half the board stands")
        for i = 2, 9 do half.pegs[i].gone = true end
        check(half:PegsLeft() == 22 and half:Spent(), "lode cave-in: (half or less, and it is spent)")
        local enough = Run.New(11)
        enough.pegs = { peg(W / 2, 300), peg(60, 400), peg(500, 400) }
        enough.quota = 30
        enough:Fire(0)
        fly(enough)
        check(enough.state == "aim" and #enough.pegs == 3 and enough.caveins == nil, "lode cave-in: not while what's left still makes the quota")
        local out = Run.New(11)
        out.pegs = { peg(W / 2, 300) }
        out.bombs = 1
        out:Fire(0)
        fly(out)
        check(out.state == "over" and #out.pegs == 1 and out.caveins == nil, "lode cave-in: out of bombs is still out of bombs")
        local off = Run.New(11)
        off.pegs = { peg(W / 2, 300) }
        Lode.CAVE_IN = false
        off:Fire(0)
        fly(off)
        Lode.CAVE_IN = true
        check(#off.pegs == 1, "lode cave-in: (the switch the tests use)")
    end

    -- classes
    do
        local fixture = Lode.SPELLS.none
        Lode.SPELLS.none = nil
        check(#Lode.CLASSES == 4 and Lode.CLASS.warrior and Lode.CLASS.mage and Lode.CLASS.rogue and Lode.CLASS.hunter, "lode classes: Warrior, Mage, Rogue, Hunter")
        local none, odd = Run.New(11), Run.New(11, "paladin")
        check(none.class == nil and odd.class == nil and none.bombs == Lode.BOMBS and not none:Twin() and not none:LongAim() and #none:Offers() == 0,
            "lode classes: a run without one has no perk, and no spells to learn")
        local w = Run.New(11, "warrior")
        check(w.class == "warrior" and w.bombs == Lode.BOMBS + 2 and w:BombsAFloor() == Lode.BOMBS + 2, "lode classes: a Warrior has two more bombs a floor")
        local w5 = Run.New(11, "warrior")
        w5.floor = 3
        w5.upgrades.fever = 1
        check(w:OreValue() == 15 and none:OreValue() == 10 and w5:OreValue() == 21 and w5:GoldValue() == 21 * 5 * 2 and Lode.WARRIOR_ORE == 1.5 and Lode.WARRIOR_BOMBS == 2
            and odd:OreValue() == 10, "lode classes: and a Warrior's pegs pay half again, gold too, at every depth")
        local mg = Run.New(11, "mage")
        local c = peg(W / 2, 300)
        mg.pegs = { c }
        mg:Fire(0)
        while mg.state == "flying" and not c.lit do mg:Tick(STEP) end
        check(not mg:Twin() and #mg.balls == 1, "lode classes: a Mage's bomb no longer splits on its first hit (the Hunter's two bombs were too like it)")
        local function crystals(r)
            local n = 0
            for _, q in ipairs(r.pegs) do if q.kind == "crystal" then n = n + 1 end end
            return n
        end
        local mg2 = Run.New(11, "mage")
        check(crystals(mg2) == Lode.CRYSTALS + Lode.MAGE_CRYSTALS and crystals(none) == Lode.CRYSTALS and Lode.MAGE_CRYSTALS == 3, "lode classes: a Mage has three more crystals on every floor")
        mg2.upgrades.geode = 1
        mg2:NextFloor()
        check(crystals(mg2) == Lode.CRYSTALS + 4, "lode classes: (and Mana Gem's on top)")
        -- and they blow up: small, or a keg's size with Arcane Explosion
        local function blast(class, spell, dist)
            local r = Run.New(11, class)
            if spell then r.upgrades.nova = 1 end
            local cr, by = peg(W / 2, 300, "crystal"), peg(W / 2 + dist, 300)
            r.pegs = { cr, by }
            r:Fire(0)
            while r.state == "flying" and not cr.gone do r:Tick(STEP) end
            return by.lit == true, r:Nova()
        end
        local near1, n1 = blast("mage", false, Lode.KEG_R * Lode.NOVA - 2)
        local far1 = blast("mage", false, Lode.KEG_R * Lode.NOVA + 2)
        local near2, n2 = blast("mage", true, Lode.KEG_R - 2)
        local far2 = blast("mage", true, Lode.KEG_R + 2)
        local plain, n3 = blast("warrior", false, 30)
        local _, n4 = blast(nil, true, 30)
        check(near1 and not far1 and n1 == Lode.NOVA, "lode classes: a Mage's crystals blow up like a small keg")
        check(near2 and not far2 and n2 == 1, "lode classes: Arcane Explosion makes that a keg's size")
        check(not plain and n3 == nil and n4 == Lode.NOVA, "lode classes: (nobody else's crystals blow up)")
        local rg = Run.New(11, "rogue")
        check(rg:GoldValue() == 100 and near(rg:Luck(), 0.1) and near(none:Luck(), 0) and none:GoldValue() == 50, "lode classes: a Rogue's gold pays double, with a little luck")
        local h = Run.New(11, "hunter")
        h.pegs = {}
        h:Fire(0.3)
        check(h:LongAim() and not w:LongAim() and h:CartWidth() == Lode.CART_W and h:Volley() == 2 and w:Volley() == 1 and #h.balls == 2 and h.bombs == Lode.BOMBS - 1
            and near(math.atan2(h.balls[1].vx, h.balls[1].vy), 0.3 - Lode.SPREAD) and near(math.atan2(h.balls[2].vx, h.balls[2].vy), 0.3 + Lode.SPREAD),
            "lode classes: a Hunter drops two bombs a shot for the one spent, either side of the aim, with a longer aim line")
        local h3 = Run.New(11, "hunter")
        h3.upgrades.multi = 1
        h3.pegs = {}
        h3:Fire(0)
        check(#h3.balls == 3 and near(h3.balls[2].vx, 0) and near(h3.balls[1].vx, -h3.balls[3].vx) and h3.balls[3].vx > 0 and h3.bombs == Lode.BOMBS - 1,
            "lode classes: Multi-Shot makes it three, one down the middle")
        local w1 = Run.New(11, "warrior")
        w1.pegs = {}
        w1:Fire(0.3)
        check(#w1.balls == 1 and near(math.atan2(w1.balls[1].vx, w1.balls[1].vy), 0.3), "lode classes: (everyone else drops one, where they aimed)")
        -- who is offered what: the class's own spells, all of them, and nothing else
        local seen = { warrior = {}, mage = {}, rogue = {}, hunter = {} }
        for seed = 1, 150 do
            for class, got in pairs(seen) do
                for _, key in ipairs(Run.New(seed, class):Offers()) do got[key] = true end
            end
        end
        local own = true
        for class, got in pairs(seen) do
            local n = 0
            for key in pairs(got) do
                n = n + 1
                if not Lode.Spell(class, key) then own = false end
            end
            if n ~= #Lode.SPELLS[class] then own = false end
        end
        check(own, "lode classes: a class is offered every one of its spells and nobody else's")
        check(seen.warrior.cleave and not seen.warrior.nova and seen.mage.nova and not seen.mage.twin and seen.hunter.multi and seen.hunter.twin
            and not seen.hunter.aimed and seen.rogue.ambush and not seen.rogue.cleave, "lode classes: (Cleave is a Warrior's; a Mage splits already)")
        check(Lode.Spell("warrior", "spare")[2] == "Battle Shout" and Lode.Spell("rogue", "spare") == nil and Lode.Spell("hunter", "rich")[2] == "Hunter's Mark" and Lode.Spell("mage", "cleave") == nil
            and Lode.UPGRADES == nil and Lode.UPGRADE == nil and Lode.UPGRADE_ITEMS == nil, "lode classes: an upgrade goes by its class's spell, and only that class has it")
        local known = { cleave = 1, blood = 1, spare = 1, rich = 1, big = 1, kegs = 1, last = 1, streak = 1, deep = 1, fever = 1, nova = 1, evoc = 1, geode = 1,
            lucky = 1, rubber = 1, ambush = 1, pick = 1, prospector = 1, multi = 1, twin = 1, cart = 1,
            heroic = 1, clap = 1, stand = 1, sheep = 1, missiles = 1, vanish = 1, seal = 1, freeze = 1, sting = 1, pet = 1 }
        local classes = 0
        for class, list in pairs(Lode.SPELLS) do
            classes = classes + 1
            check(Lode.CLASS[class] ~= nil and #list >= 7, "lode spells: " .. class .. " is a real class with seven spells or more")
            local keys, names = {}, {}
            for _, u in ipairs(list) do
                check(known[u[1]] and not keys[u[1]] and not names[u[2]] and #u[3] <= 60 and u[4] >= 1 and type(u[5]) == "string" and not u[5]:find("\\", 1, true)
                    and Lode.UpgradeIcon(u[1], class) == "Interface\\Icons\\" .. u[5], "lode spells: " .. class .. "'s " .. u[2] .. " does something real, once, with a short line and its icon")
                keys[u[1]], names[u[2]] = true, true
            end
        end
        check(classes == 4 and Lode.UpgradeIcon("nova", "warrior") == 134400, "lode spells: four spellbooks (and a spell that isn't the class's has the question mark)")
        for _, cl in ipairs(Lode.CLASSES) do
            check(type(cl.color) == "table" and #cl.color == 3 and #cl[3] <= 60, "lode classes: " .. cl[1] .. " has its colour and a short perk line")
        end
        Lode.SPELLS.none = fixture
    end

    -- 0.20.0: no two classes share an upgrade, and the ten that came of that
    do
        local owner, shared = {}, false
        for class, list in pairs(Lode.SPELLS) do
            if class ~= "none" then
                for _, u in ipairs(list) do
                    if owner[u[1]] then shared = true end
                    owner[u[1]] = class
                end
            end
        end
        check(not shared and owner.spare == "warrior" and owner.rich == "hunter" and owner.lucky == "rogue" and owner.kegs == "mage",
            "lode spells: no upgrade belongs to two classes")
        local realCave, realCart = Lode.CAVE_IN, Lode.CART_W
        Lode.CAVE_IN, Lode.CART_W = false, -1
        local function one(key, n)
            local r = Run.New(11)
            if key then r.upgrades[key] = n or 1 end
            return r
        end
        -- Heroic Strike
        local r = one("heroic")
        r.pegs = { peg(W / 2, 300) }
        r:Fire(0)
        fly(r)
        local first = r.last.gain
        r.pegs = { peg(W / 2, 300) }
        r:Fire(0)
        fly(r)
        check(first == 20 and r.last.gain == 10, "lode spells: Heroic Strike doubles the first bomb of a floor, and only that one")
        r:NextFloor()
        check(r.floorShots == 0, "lode spells: (the next floor has a first bomb of its own)")
        -- Thunder Clap
        r = one("clap")
        local close, far = peg(W / 2 + 40, H - 90), peg(W / 2 + 40, H - 300)
        r.pegs = { close, far }
        r:Fire(0)
        fly(r)
        check(r.last.gain == 10 and close.gone and not far.gone and not far.lit, "lode spells: Thunder Clap mines what's near where the bomb lands")
        local plain = one()
        local same = peg(W / 2 + 40, H - 90)
        plain.pegs = { same }
        plain:Fire(0)
        fly(plain)
        check(plain.last.gain == 0 and not same.gone, "lode spells: (nothing does without it)")
        r.pegs = { peg(W / 2, H - 60) }
        r.landed = {}
        r:Land({ x = W / 2, y = 200, ore = 0 }, true)
        check(not r.pegs[1].lit, "lode spells: (nor a bomb that never came down)")
        -- Last Stand
        r = one("stand")
        r.pegs, r.bombs = {}, 1
        r:Fire(0)
        fly(r)
        check(r.state == "aim" and r.bombs == Lode.STAND and r.stood and has(r.events, "bomb", "stand"), "lode spells: Last Stand gives three bombs when you run out")
        r.bombs = 1
        r:Fire(0)
        fly(r)
        check(r.state == "over" and r.bombs == 0, "lode spells: once a run")
        r = one("stand")
        r.pegs, r.bombs, r.quota = { peg(W / 2, 300) }, 1, 10
        r:Fire(0)
        fly(r)
        check(r.state == "choose" and not r.stood, "lode spells: (it isn't spent on a floor that was cleared)")
        -- Polymorph
        r = one("sheep")
        r.pegs = {}
        r:Fire(0)
        local ball = r.balls[1]
        r:Mine(peg(10, 300), ball)
        r:Mine(peg(40, 300), ball)
        check(ball.ore == 50 + 10, "lode spells: Polymorph pays the first ore peg of a shot like gold")
        r.state, r.balls = "aim", {}
        r:Fire(0)
        ball = r.balls[1]
        r:Mine(peg(10, 300, "gold"), ball)
        r:Mine(peg(40, 300), ball)
        r:Mine(peg(70, 300), ball)
        check(ball.ore == 50 + 50 + 10, "lode spells: (the first ORE peg, on every shot)")
        -- Seal Fate
        r = one("lucky", 10)
        r.pegs = {}
        r:Fire(0)
        r:Mine(peg(10, 300), r.balls[1])
        local double = r.balls[1].ore
        r = one("lucky", 10)
        r.upgrades.seal = 1
        r.pegs = {}
        r:Fire(0)
        r:Mine(peg(10, 300), r.balls[1])
        check(double == 20 and r.balls[1].ore == 30, "lode spells: Seal Fate makes lucky ore triple")
        -- Arcane Missiles
        local function crystal(key)
            local c = one(key)
            local cr = peg(W / 2, 300, "crystal")
            c.pegs = { cr }
            c:Fire(0.02)
            while c.state == "flying" and not cr.gone do c:Tick(STEP) end
            return c
        end
        local two, three = crystal(), crystal("missiles")
        check(#two.balls == 2 and #three.balls == 3 and near(three.balls[3].vx, three.balls[2].vx / 4) and three.balls[3].vx ~= 0,
            "lode spells: Arcane Missiles splits a bomb in three at a crystal, the third nearly straight down")
        -- Vanish
        r = one("vanish")
        r.pegs = {}
        local bombs = r.bombs
        r:Fire(0)
        fly(r)
        check(r.bombs == bombs and r.vanished and has(r.events, "bomb", "vanish"), "lode spells: Vanish gives back a shot that mined nothing")
        r:Fire(0)
        fly(r)
        check(r.bombs == bombs - 1, "lode spells: once a floor")
        r:NextFloor()
        check(r.vanished == nil, "lode spells: (and again on the next)")
        r = one("vanish")
        r.pegs = { peg(W / 2, 300) }
        r:Fire(0)
        fly(r)
        check(r.bombs == bombs - 1 and not r.vanished, "lode spells: (a shot that mined something is just spent)")
        -- Freezing Trap
        r = one("freeze")
        r.pegs = {}
        local x0 = r.cart.x
        r:Fire(0)
        r:Tick(STEP)
        r:Tick(STEP)
        check(r.cart.x == x0, "lode spells: Freezing Trap holds the bucket still while the bomb is in the air")
        fly(r)
        r:Idle(0.01)
        check(near(r.cart.x, x0 + Lode.CART_SPEED * 0.01), "lode spells: (it slides again while you aim)")
        -- Serpent Sting
        local function twice(key)
            local c = one(key)
            local pg = peg(W / 2, 300)
            c.pegs = { pg }
            c:Fire(0)
            c:Hit(pg, c.balls[1])
            c:Hit(pg, c.balls[1])
            return c.balls[1].ore
        end
        check(twice() == 10 and twice("sting") == 15, "lode spells: Serpent Sting pays half again for a peg hit twice")
        -- Call Pet
        r = one("pet", 2)
        r:NextFloor()
        local gone, other = 0, 0
        for _, q in ipairs(r.pegs) do
            if q.gone then
                gone = gone + 1
                if q.kind ~= "ore" then other = other + 1 end
            end
        end
        check(gone == 2 * Lode.PET and other == 0 and r.ore == gone * r:OreValue() and r.total == r.ore and #r.pegs == Lode.PEGS,
            "lode spells: Call Pet digs up three ore pegs a floor each time it's taken, and banks them")
        local none = one()
        none:NextFloor()
        check(none.ore == 0, "lode spells: (nothing is dug without it)")
        Lode.CAVE_IN, Lode.CART_W = realCave, realCart
        -- on the board
        check(#Lode.Spell("warrior", "stand")[3] <= 60 and Lode.Spell("hunter", "freeze")[2] == "Freezing Trap", "lode spells: (their lines)")
    end

    -- the new upgrades
    do
        Lode.CAVE_IN = false
        local realCart = Lode.CART_W
        Lode.CART_W = -1
        -- Powder Store, Geodes
        local r = Run.New(21)
        r.upgrades.kegs, r.upgrades.geode = 2, 1
        r:NextFloor()
        local kegs, crystals = 0, 0
        for _, q in ipairs(r.pegs) do
            if q.kind == "keg" then kegs = kegs + 1 elseif q.kind == "crystal" then crystals = crystals + 1 end
        end
        check(kegs == Lode.KEGS + 2 and crystals == Lode.CRYSTALS + 1 and #r.pegs == Lode.PEGS, "lode upgrades: Powder Store and Geodes add kegs and crystals")
        -- Ambush: the first peg of a shot
        local a = Run.New(11)
        a.upgrades.ambush = 1
        a.pegs = { peg(W / 2, 300), peg(W / 2 - 5, 380) }
        a.pegsHit = 0
        local ball = { ore = 0 }
        a:Mine(a.pegs[1], ball)
        a:Mine(a.pegs[2], ball)
        check(ball.ore == 50 + 10, "lode upgrades: Ambush pays the first peg of a shot five times over")
        a.upgrades.ambush = 2
        a.pegsHit = 0
        a.pegs[1].lit = nil
        ball.ore = 0
        a:Mine(a.pegs[1], ball)
        check(ball.ore == 100, "lode upgrades: (ten times, taken twice)")
        -- Hot Streak: from the 8th peg on
        local hs = Run.New(11)
        hs.upgrades.streak = 1
        hs.pegs = {}
        local b2 = { ore = 0 }
        for i = 1, 9 do
            hs.pegs[i] = peg(20 * i, 300)
            hs:Mine(hs.pegs[i], b2)
        end
        check(b2.ore == 7 * 10 + 2 * 20, "lode upgrades: Hot Streak doubles the 8th peg of a shot and after")
        -- Last Gasp
        local lg = Run.New(11)
        lg.upgrades.last = 1
        lg.pegs = { peg(10, 300), peg(40, 300) }
        local b3 = { ore = 0 }
        lg:Mine(lg.pegs[1], b3)
        lg.bombs = 0
        lg:Mine(lg.pegs[2], b3)
        check(b3.ore == 10 + 30, "lode upgrades: Last Gasp triples what the floor's last bomb mines")
        -- Pick Pocket
        local pp = Run.New(11)
        pp.upgrades.pick = 1
        pp.pegs = { peg(10, 300, "gold"), peg(40, 300, "gold"), peg(70, 300) }
        local bombs = pp.bombs
        pp.rand = function() return 0.2 end
        pp:Mine(pp.pegs[1], { ore = 0 })
        pp:Mine(pp.pegs[3], { ore = 0 })
        check(pp.bombs == bombs + 1 and has(pp.events, "bomb", "pick"), "lode upgrades: Pick Pocket: a gold vein can give a bomb back")
        pp.rand = function() return 0.5 end
        pp.given = nil
        pp:Mine(pp.pegs[2], { ore = 0 })
        check(pp.bombs == bombs + 1 and pp.given == nil, "lode upgrades: (one time in three)")
        -- Cleave
        local cl = Run.New(11)
        cl.upgrades.cleave = 1
        local hitMe, near1, far1 = peg(W / 2, 300), peg(W / 2 + 30, 320), peg(W / 2 - 50, 300)
        cl.pegs = { hitMe, near1, far1 }
        cl:Fire(0)
        while cl.state == "flying" and not hitMe.lit do cl:Tick(STEP) end
        check(hitMe.lit and near1.lit and not far1.lit and cl.balls[1].ore == 20, "lode upgrades: Cleave mines the nearest peg next to the one hit")
        local cl2 = Run.New(11)
        cl2.upgrades.cleave = 2
        local h2, f2 = peg(W / 2, 300), peg(W / 2 - 50, 300)
        cl2.pegs = { h2, f2 }
        cl2:Fire(0)
        while cl2.state == "flying" and not h2.lit do cl2:Tick(STEP) end
        check(f2.lit, "lode upgrades: (further, taken twice)")
        -- Bloodthirst
        local bt = Run.New(11)
        bt.upgrades.blood = 1
        bt.pegs = { peg(W / 2, 300) }
        bt:Fire(0)
        while bt.state == "flying" and not bt.pegs[1].lit do bt:Tick(STEP) end
        bt.pegsHit = 10
        local before = bt.bombs
        fly(bt)
        check(bt.bombs == before and bt.ore == 15 and bt.total == 15 and bt.last.gain == 15 and has(bt.events, "bonus", "blood").gain == 5,
            "lode upgrades: Bloodthirst pays half again for a ten-peg shot")
        local bt2 = Run.New(11)
        bt2.upgrades.blood = 1
        bt2.pegs = { peg(W / 2, 300) }
        bt2:Fire(0)
        fly(bt2)
        check(bt2.ore == 10 and not has(bt2.events, "bonus"), "lode upgrades: (not for a smaller one)")
        -- Arcane Explosion, Evocation
        local ae = Run.New(11)
        ae.upgrades.nova, ae.upgrades.evoc = 1, 1
        local cr, by, beyond = peg(W / 2, 300, "crystal"), peg(W / 2 + 30, 320), peg(W / 2 + 60, 300)
        ae.pegs = { cr, by, beyond }
        ae:Fire(0)
        while ae.state == "flying" and not cr.lit do ae:Tick(STEP) end
        check(cr.gone and by.gone and by.lit and not beyond.lit and #ae.balls == 2 and has(ae.events, "blast").r == Lode.KEG_R * Lode.NOVA,
            "lode upgrades: Arcane Explosion: a crystal blows up like a small keg (and still splits the bomb)")
        check(ae.bombs == Lode.BOMBS and has(ae.events, "bomb", "evoc") and ae.gifts == 1, "lode upgrades: Evocation: a crystal gives the bomb back")
        ae.given = nil
        check(ae:GiveBomb("evoc") == true and ae.gifts == 2, "lode upgrades: an upgrade gives a bomb back twice a floor")
        ae.given = nil
        check(ae:GiveBomb("pick") == false and ae.bombs == Lode.BOMBS + 1 and ae:GiveBomb("cart") == true and ae.bombs == Lode.BOMBS + 2,
            "lode upgrades: then no more, though the cart still does")
        ae:NextFloor()
        check(ae.gifts == 0, "lode upgrades: (a new floor, two more)")
        -- Multi-Shot
        local ms = Run.New(11)
        ms.upgrades.multi = 1
        ms.pegs = {}
        ms:Fire(0.2)
        check(#ms.balls == 2 and ms.bombs == Lode.BOMBS - 1 and near(ms.balls[1].vx, Lode.SPEED * math.sin(0.2 - Lode.SPREAD))
            and near(ms.balls[2].vx, Lode.SPEED * math.sin(0.2 + Lode.SPREAD)), "lode upgrades: Multi-Shot drops two bombs for one, a little apart")
        Lode.CART_W, Lode.CAVE_IN = realCart, true
    end

    -- a whole run of each class plays out, ends, and keeps to the rules
    do
        local fine = true
        for _, c in ipairs(Lode.CLASSES) do
            for seed = 1, 3 do
                local r = Run.New(seed * 13, c[1])
                local aim = Lode.Rng(seed)
                local n = 0
                while r.state ~= "over" and n < 400 and r.floor < 6 do
                    if r.state == "choose" then
                        r:Choose(1 + n % #r.offers)
                    else
                        if not r:Fire((aim() * 2 - 1) * Lode.MAX_AIM) then fine = "stuck" break end
                        fly(r)
                        if r.state == "flying" or r.bombs < 0 or r.ore ~= math.floor(r.ore) then fine = false end
                        if r.state == "aim" and r:Spent() then fine = "dead end" end
                        if r.cart.x < r:CartWidth() / 2 - 1e-6 or r.cart.x > W - r:CartWidth() / 2 + 1e-6 then fine = "cart off the board" end
                    end
                    n = n + 1
                end
            end
        end
        check(fine == true, "lode: every class plays whole runs without a dead end, a stuck shot or a runaway cart (" .. tostring(fine) .. ")")
    end

    -- the screen: picking a class, the cart, the news
    do
        ns.Editor:ShowTab("games")
        Games:SetMode("lode")
        ns.db.games.lode = nil
        Lode.run, Lode.picking, Lode.showScores = nil, nil, nil
        Lode:Refresh()
        local board, side, o = Lode.board, Lode.side, Lode.overlay
        local bl, bt, bw, bh = STUB.rect(board)
        STUB.Script(o.start, "OnClick")
        check(Lode.run == nil and Lode.picking and o:IsShown() and o.title:GetText() == "Pick a class" and o.start.label:GetText() == "Back"
            and o.classes[1]:IsShown() and o.classes[4]:IsShown() and not o.scoreTitle:IsShown() and not o.tiles[1]:IsShown(),
            "lode screen: Start run asks for a class")
        local c1l, c1t, cw, ch = STUB.rect(o.classes[1])
        local c2l = STUB.rect(o.classes[2])
        local c4l = STUB.rect(o.classes[4])
        local _, stt, _, sth = STUB.rect(o.start)
        check(near(c1l - bl, (bl + bw) - (c4l + cw)) and near(c2l - (c1l + cw), 8) and c1l > bl and c1t <= stt - sth - 8
            and c1t - ch >= bt - bh + Lode.POCKET_H, "lode screen: four class tiles in a row, centred on the board under the button")
        check(o.classes[2].name:GetText() == "Mage" and o.classes[2].desc:GetText() == Lode.CLASS.mage[3]
            and o.classes[2].own:GetText() == "8 Mage spells to learn" and o.classes[4].own:GetText() == "7 Hunter spells to learn"
            and o.classes[2].icon:GetTexture() == Lode.CLASS_SHEET and not o.classes[2].last:IsShown(),
            "lode screen: a tile says the class, its perk and how many spells it has")
        STUB.Script(board, "OnClick")
        check(Lode.run == nil, "lode screen: (the board takes no shots behind the picker)")
        STUB.Script(o.start, "OnClick")
        check(not Lode.picking and o.title:GetText() == "Poggle" and not o.classes[1]:IsShown(), "lode screen: Back leaves the picker")
        STUB.Script(o.start, "OnClick")
        STUB.Script(o.classes[2], "OnClick")
        local run = Lode.run
        check(run and run.class == "mage" and not Lode.picking and not o:IsShown() and Lode.Saved().class == "mage"
            and side.seam:GetText() == "Copper seam, Mage", "lode screen: picking one starts the run as that class")
        -- the cart is drawn where the rules have it
        local cl, ct, cwid, chgt = STUB.rect(Lode.cart)
        check(Lode.cart:IsShown() and near(cl + cwid / 2, bl + run.cart.x) and near(cwid, run:CartWidth()) and near(ct - chgt, bt - bh + 5)
            and ct <= bt - bh + Lode.POCKET_H, "lode screen: the cart sits in the strip along the bottom, where the rules have it")
        run.upgrades.cart = 2
        run.cart.x = 200
        Lode:Refresh()
        cl, ct, cwid = STUB.rect(Lode.cart)
        check(near(cwid, Lode.CART_W * 1.5) and near(cl + cwid / 2, bl + 200), "lode screen: (wider and elsewhere when they say so)")
        check(Lode.cart.left == nil and Lode.cart:GetAlpha() == 1, "lode screen: the bucket has no count on it any more")
        -- a catch, a bomb back and a cave-in are all said on the board
        local function shown(text)
            for _, f in ipairs(Lode.floats) do if f:IsShown() and f:GetText() == text then return f end end
        end
        run.events = { { kind = "land", x = 200, gain = 30, caught = true }, { kind = "bomb", why = "cart", x = 200, y = 500 } }
        STUB.sounds = {}
        Lode:ShowEvents()
        check(shown("+30") and shown("Free bomb!") and Lode.cart.flash:IsShown() and STUB.sounds[#STUB.sounds] == SOUNDKIT.IG_QUEST_LIST_COMPLETE,
            "lode screen: a catch is called out, the bucket flashes and chimes")
        run.events = { { kind = "bomb", why = "stand" }, { kind = "bomb", why = "vanish" }, { kind = "bomb", why = "evoc" } }
        Lode:ShowEvents()
        check(shown("Last Stand! +3 bombs") and shown("Vanish! +1 bomb") and shown("+1 bomb"), "lode screen: Last Stand and Vanish say their names when they give bombs back")
        run.events = { { kind = "bomb", why = "evoc", x = 100, y = 200 }, { kind = "cavein" } }
        Lode:ShowEvents()
        check(shown("+1 bomb") and shown("Cave-in! Fresh rock"), "lode screen: so are a bomb back and a cave-in")
        -- the message after a shot
        run.last = { gain = 40, landed = { { ore = 40, gain = 40, caught = true } } }
        Lode:ShotOver()
        check(Lode.message:GetText() == "+40 ore, bomb caught.", "lode screen: the message says what the shot made and that the bomb came back")
        run.last = { gain = 0, landed = { { ore = 0, gain = 0, caught = false } } }
        Lode:ShotOver()
        check(Lode.message:GetText() == "Nothing hit.", "lode screen: (or that it hit nothing)")
        -- Aimed Shot: twice the aiming dots
        run.pegs = {}
        run.state = "aim"
        STUB.cursorX, STUB.cursorY = bl + W / 2 + 40, bt - 400
        Lode:Refresh()
        STUB.Script(board, "OnUpdate", 0.016)
        local dots = 0
        for _, d in ipairs(Lode.dots) do if d:IsShown() then dots = dots + 1 end end
        run.class = "hunter"
        STUB.Script(board, "OnUpdate", 0.016)
        local more = 0
        for _, d in ipairs(Lode.dots) do if d:IsShown() then more = more + 1 end end
        check(dots == 14 and more > dots and #Lode.dots == 28, "lode screen: a Hunter sees more of the path")
        run.class = nil
        Lode:Refresh()
        -- the mouse level with the mortar aims nearly flat
        STUB.cursorX, STUB.cursorY = bl + 20, bt - Lode.LAUNCH_Y
        check(near(Lode:AimAngle(), -Lode.MAX_AIM), "lode screen: the mouse beside the mortar aims as flat as it goes")
        -- next time the picker remembers the class
        Lode:NewRun()
        check(Lode.picking and o.classes[2].last:IsShown() and not o.classes[1].last:IsShown(), "lode screen: the picker marks the class played last")
        STUB.Script(o.classes[4], "OnClick")
        check(Lode.run.class == "hunter" and Lode.run ~= run and side.seam:GetText() == "Copper seam, Hunter", "lode screen: New run from the picker starts over as the class picked")
        Lode.run, Lode.picking = nil, nil
        ns.db.games.lode = nil
        Lode:Refresh()
        STUB.cursorX, STUB.cursorY = 0, 0
        Games:SetMode("wowdle")
        ns.Editor:ShowTab("home")
    end
end

-- 0.19.0: Motherlode, the corners the mutation check found untested ---------------------------------
do
    local Lode, Games = ns.Lode, ns.Games
    local Run = Lode.Run
    local W, H, STEP = Lode.W, Lode.H, Lode.STEP
    local function peg(x, y, kind) return { x = x, y = y, kind = kind or "ore", hits = 0 } end
    -- a bomb that timed out over the cart isn't caught
    local r = Run.New(11)
    r.landed = {}
    r:Land({ x = W / 2, y = 200, ore = 0 }, true)
    check(r.bombs == Lode.BOMBS and r.landed[1].caught == false, "lode gaps: a bomb that never came down isn't caught, even over the cart")
    -- what's mined doesn't count toward what's left
    local q = Run.New(11)
    q.pegs = { peg(10, 300), peg(40, 300) }
    q.pegs[2].gone = true
    check(q:Potential() == 10 and q:PegsLeft() == 1, "lode gaps: pegs already gone aren't worth anything")
    -- Cleave only reaches so far
    local c = Run.New(11)
    c.upgrades.cleave = 1
    local hit, far = peg(W / 2, 300), peg(W / 2 - 50, 300)
    c.pegs = { hit, far }
    Lode.CAVE_IN = false
    c:Fire(0)
    while c.state == "flying" and not hit.lit do c:Tick(STEP) end
    Lode.CAVE_IN = true
    check(hit.lit and not far.lit, "lode gaps: Cleave doesn't reach a peg further off than its range")
    -- the board takes no shots while a class is being picked in the middle of a run
    ns.Editor:ShowTab("games")
    Games:SetMode("lode")
    Lode:NewRun(5, "warrior")
    local run = Lode.run
    -- 0.20.0: the bomb is the class's colour, and the bucket slides while you aim
    do
        local function rgb(tex) local v = tex.__vertex return v[1], v[2], v[3], v[4] end
        local wc = Lode.CLASS.warrior.color
        local art = Lode.ballArt[1]
        local r1, g1, b1, a1 = rgb(art)
        local r2, g2, b2 = rgb(art.glow)
        local r3, g3, b3, a3 = rgb(art.trail[2])
        local r4, g4, b4 = rgb(Lode.mortarGlow)
        local r5 = rgb(Lode.ballArt[#Lode.ballArt])
        check(r1 == wc[1] and g1 == wc[2] and b1 == wc[3] and a1 == 1 and r2 == wc[1] and g2 == wc[2] and b2 == wc[3] and r3 == wc[1] and g3 == wc[2] and b3 == wc[3]
            and a3 > 0 and a3 < 0.6 and r4 == wc[1] and g4 == wc[2] and b4 == wc[3] and r5 == wc[1], "lode screen: a Warrior's bombs, their glow, sparks and the mortar are Warrior tan")
        Lode:NewRun(5, "mage")
        local mc = Lode.CLASS.mage.color
        r1, g1, b1 = rgb(art)
        check(r1 == mc[1] and g1 == mc[2] and b1 == mc[3] and mc[3] > mc[1], "lode screen: a Mage's are Mage blue")
        Lode:NewRun(5, false)
        r1, g1, b1 = rgb(art)
        r2, g2, b2 = rgb(art.glow)
        check(r1 == 1 and g1 == 0.80 and b1 == 0.32 and r2 == 1 and g2 == 0.60 and b2 == 0.15, "lode screen: (without a class, the fiery one it always was)")
        Lode:NewRun(5, "warrior")
        run = Lode.run
        -- the spells taken are listed under the class's own names
        run.upgrades.spare, run.upgrades.nova = 1, 1
        Lode:Refresh()
        local ups = Lode.side.ups
        check(ups[1]:IsShown() and ups[1].name:GetText() == "Battle Shout" and ups[1].icon:GetTexture() == "Interface\\Icons\\Ability_Warrior_BattleShout"
            and not ups[2]:IsShown(), "lode screen: a Warrior's extra bomb is listed as Battle Shout (and a Mage's spell isn't listed at all)")
        run.upgrades = {}
        Lode:Refresh()
        local x0 = run.cart.x
        STUB.Script(Lode.board, "OnUpdate", 0.02)
        local left, _, width = STUB.rect(Lode.cart)
        local bl = STUB.rect(Lode.board)
        check(near(run.cart.x, x0 + Lode.CART_SPEED * 0.02) and near(left + width / 2, bl + run.cart.x), "lode screen: the bucket slides while you aim, and is drawn where it is")
    end
    Lode:NewRun()
    local x1 = run.cart.x
    STUB.Script(Lode.board, "OnUpdate", 0.02)
    check(run.cart.x == x1, "lode screen: (it waits while a class is being picked)")
    STUB.Script(Lode.board, "OnClick")
    check(Lode.picking and Lode.run == run and run.shots == 0 and run.state == "aim" and not Lode.catcher:IsShown(),
        "lode gaps: no shot is fired behind the class picker")
    -- New run with a bomb in the air: the shot waits behind the picker, and goes on if you back out
    Lode.picking = nil
    run.pegs = {}
    run:Fire(0)
    STUB.Script(Lode.board, "OnUpdate", 0.02)
    local y0 = run.balls[1].y
    STUB.Script(Lode.side.newRun, "OnClick")
    check(Lode.picking and Lode.run == run and run.state == "flying" and not Lode.side.newRun.armed, "lode: New run works with a bomb in the air, at one click")
    STUB.Script(Lode.board, "OnUpdate", 0.02)
    check(run.balls[1].y == y0 and run.state == "flying", "lode: the bomb waits while a class is picked")
    Lode.picking = nil
    STUB.Script(Lode.board, "OnUpdate", 0.02)
    check(run.balls[1].y > y0, "lode: and carries on if you go back to the run")
    STUB.Script(Lode.side.newRun, "OnClick")
    STUB.Script(Lode.overlay.classes[2], "OnClick")
    check(Lode.run ~= run and Lode.run.class == "mage" and Lode.run.state == "aim" and Lode.run.shots == 0 and not Lode.picking,
        "lode: picking a class starts over, bomb in the air or not")
    -- and over the upgrade tiles: the picker comes first, Back returns to the tiles
    do
        local m, o = Lode.run, Lode.overlay
        m.pegs, m.quota = {}, 0
        m:Fire(0)
        for _ = 1, 3000 do
            if m.state ~= "flying" then break end
            STUB.Script(Lode.board, "OnUpdate", 0.02)
        end
        check(m.state == "choose" and o.tiles[1]:IsShown() and not o.classes[1]:IsShown(), "lode: (a cleared floor shows its tiles)")
        STUB.Script(Lode.side.newRun, "OnClick")
        check(Lode.picking and o.classes[1]:IsShown() and not o.tiles[1]:IsShown() and o.title:GetText() == "Pick a class", "lode: New run works over the upgrade tiles too")
        STUB.Script(o.start, "OnClick")
        check(not Lode.picking and o.tiles[1]:IsShown() and not o.classes[1]:IsShown() and Lode.run == m and m.state == "choose", "lode: and Back returns to them")
    end
    Lode.run, Lode.picking = nil, nil
    ns.db.games.lode = nil
    Lode:Refresh()
    Games:SetMode("wowdle")
    ns.Editor:ShowTab("home")
end

-- 0.20.0: Angler, the idle fishing game -----------------------------------------------------------
do
    local A, Games = ns.Angler, ns.Games
    local realRandom = A.Random
    local function fresh()
        ns.db.games.angler = nil
        A.buff, A.school, A.schoolAt, A.note = nil, nil, nil, nil
        return A.Saved()
    end
    local g = fresh()
    local t0 = ns.Now()

    -- crew, casting and prices
    check(g.fish == 0 and g.pearls == 0 and g.earned == 0 and A:Rate() == 0 and A:Cost(1) == 15 and A:CastValue() == 1 and #A.CREW == 14,
        "angler: starts with nothing, a rod costs 15 and a cast lands one fish")
    check(A:Buy(1) == false and A:Owned(1) == 0, "angler: nothing is bought without the fish for it")
    for _ = 1, 15 do A:Cast() end
    check(g.fish == 15 and g.total == 15 and g.life == 15 and g.casts == 15, "angler: casting by hand catches fish, and is counted")
    check(A:Buy(1) == 1 and g.fish == 0 and A:Owned(1) == 1 and A:Cost(1) == 17 and near(A:Rate(), 0.2) and A:Buy(99) == false,
        "angler: a rod costs its price, the next one more, and it fishes by itself")
    -- ten at a time, and as many as the fish will buy
    g.own, g.fish = {}, 1000
    local ten = 0
    for k = 0, 9 do ten = ten + math.floor(15 * 1.15 ^ k + 0.5) end
    check(A:Cost(1, 10) == ten and A:Buy(1, 10) == 10 and A:Owned(1) == 10 and near(g.fish, 1000 - ten), "angler: ten at once cost what ten one by one would")
    g.own, g.fish = {}, 100
    local n = A:Affordable(1)
    check(n == 4 and A:Cost(1, 4) <= 100 and A:Cost(1, 5) > 100 and A:Buy(1, "max") == 4 and A:Owned(1) == 4 and g.fish < 15 + 30,
        "angler: Buy max takes as many as the fish will buy")
    g.fish = 0
    check(A:Buy(1, "max") == false and A:Buy(1, 10) == false and A:Owned(1) == 4, "angler: (and none when there's nothing to buy with)")

    -- time passing: full speed for a short gap, half speed and capped when away
    g.own, g.fish, g.total, g.t = { rod = 1 }, 0, 0, t0
    local gain, away = A:Settle(t0 + 30)
    check(near(gain, 6) and away == false and near(g.fish, 6) and g.t == t0 + 30, "angler: the crew's catch is counted up to now")
    gain = A:Settle(t0 + 30)
    check(gain == 0 and near(g.fish, 6), "angler: (once)")
    gain, away = A:Settle(t0 + 30 + 600)
    check(near(gain, 600 * 0.2 * 0.5) and away == true, "angler: away for a while, the crew fishes at half speed")
    gain, away = A:Settle(t0 + 630 + 100 * 3600)
    check(near(gain, A.AWAY_CAP * 0.2 * 0.5) and away == true, "angler: and for eight hours at most")
    check(A:Settle(t0) == 0, "angler: a clock that went backwards catches nothing")
    -- milestones double a kind
    check(A.Doubles(9) == 0 and A.Doubles(10) == 1 and A.Doubles(25) == 2 and A.Doubles(99) == 3 and A.Doubles(100) == 4
        and A.NextMilestone(0) == 10 and A.NextMilestone(10) == 25 and A.NextMilestone(100) == 150 and A.Doubles(299) == 7 and A.Doubles(300) == 8
        and A.NextMilestone(300) == nil, "angler: the 10th, 25th, 50th and 100th of a kind double it, and every 50th after to the 300th")
    g.own = { rod = 10, net = 2 }
    check(near(A:RateOf(1), 10 * 0.2 * 2) and near(A:Each(1), 0.4) and near(A:RateOf(2), 3) and near(A:Rate(), 7), "angler: what each kind catches adds up")
    g.own = { rig = 1 }
    check(near(A:Rate(), 4000) and A:CastValue() == 200, "angler: a cast is worth a twentieth of a second's catch")
    check(A.Short(999) == "999" and A.Short(1234) == "1,234" and A.Short(999999) == "999,999" and A.Short(1234567) == "1.23M"
        and A.Short(2.5e9) == "2.50B" and A.Short(3e12) == "3.00T" and A.Short(4e15) == "4.00Q" and A.Short(5e18) == "5.00Qi", "angler: big numbers are shortened")

    -- tackle: one-off upgrades for the voyage
    g = fresh()
    g.own, g.fish = { rod = 10 }, 50
    check(A:BuyTackle("hooks") == false and A:BuyTackle("nonsense") == false, "angler tackle: it costs fish")
    g.fish = 100
    local cast = A:CastValue()
    check(A:BuyTackle("hooks") == true and A:Has("hooks") and near(g.fish, 0) and A:CastValue() == cast * 2 and A:BuyTackle("hooks") == false,
        "angler tackle: Sharp Hooks doubles a cast, once")
    g.fish = 1000 check(A:BuyTackle("hooks") == false and g.fish == 1000, "angler tackle: (a piece is only bought once, fish or no fish)") g.tackle.barbs, g.tackle.lure = true, true
    check(A:CastValue() == cast * 8, "angler tackle: the three hooks stack")
    g.tackle = {}
    local rate = A:Rate()
    g.tackle.charts = true
    check(near(A:Rate(), rate * 1.25), "angler tackle: Tide Charts is a quarter more from all crew")
    g.tackle.sonar, g.tackle.shanties = true, true
    check(near(A:Rate(), rate * 1.25 ^ 3), "angler tackle: (three of those stack)")
    g.tackle = {}
    check(A:AwayRate() == 0.5 and A:AwayCap() == 8 * 3600, "angler tackle: away is half speed for eight hours to begin with")
    g.tackle.lanterns, g.tackle.hold = true, true
    check(A:AwayRate() == 0.75 and A:AwayCap() == 16 * 3600, "angler tackle: Night Lanterns and a Bigger Hold make away better")
    g.tackle.shift, g.tackle.cold = true, true
    check(A:AwayRate() == 1 and A:AwayCap() == 24 * 3600, "angler tackle: Night Shift and Cold Storage better still")
    g.t = t0
    gain = A:Settle(t0 + 20 * 3600)
    check(near(gain, 20 * 3600 * A:Rate()), "angler tackle: (and the catch while away follows)")
    local priced = true
    for _, t in ipairs(A.TACKLE) do
        if not (A.GEAR[t[1]] == t and t[4] > 0 and #t[3] <= 60) then priced = false end
    end
    check(priced and #A.TACKLE == 12 + 6 + 2 * #A.CREW and #A.TACKLE == 46, "angler tackle: 46 pieces, each with a price and a short line")
    -- the long game (Jake: "aim for longevity"): six more crew, two upgrades for every kind, late tackle
    do
        local keep = { g.own, g.tackle, g.fish, g.perks, g.earned, g.trophies }
        g.own, g.tackle, g.perks, g.earned, g.trophies = { kraken = 1 }, {}, {}, 0, {}
        local base = A:Each(12)
        check(A.CREW[9][1] == "sub" and A.CREW[14][1] == "rift" and A.CREW[14][3] == 1.8e16 and base == 1.7e9 and A.CREW[12][2] == "Kraken", "angler long game: fourteen kinds of crew, up to an Abyssal Rift")
        local ratios = true
        for i = 2, #A.CREW do
            local cost, catch = A.CREW[i][3] / A.CREW[i - 1][3], A.CREW[i][4] / A.CREW[i - 1][4]
            if cost < 7 or cost > 20 or catch < 6 or catch > 10 or cost <= catch then ratios = false end
        end
        check(ratios, "angler long game: each kind costs more than it out-catches the last (so the next one is always further off)")
        check(A.GEAR.kraken2 and A.GEAR.kraken2[2] == "Better Kraken" and A.GEAR.kraken2[4] == 6e13 * 40 and A.GEAR.kraken3[2] == "Master Kraken" and A.GEAR.kraken3[4] == 6e13 * 2000
            and A.GEAR.rod2[3] == "Each Fishing Rod catches twice as much." and A.GEAR.rod2[5] == A.CREW[1][5], "angler long game: Better and Master tackle for every kind of crew")
        g.tackle.kraken2 = true
        local two = A:Each(12)
        g.tackle.kraken3 = true
        check(two == base * 2 and A:Each(12) == base * 4 and A:Each(11) == A.CREW[11][4], "angler long game: each doubles that kind, and only that kind")
        g.tackle = {}
        g.tackle.deep, g.tackle.light = true, true
        check(near(A:Bonus(), 1.25 * 1.25), "angler long game: Deep Charts and the Lighthouse are 25% each")
        g.tackle.ancient = true
        check(near(A:Bonus(), 1.25 * 1.25 * 1.5), "angler long game: Charts of the Ancients 50%")
        g.tackle = {}
        local cast = A:CastValue()
        g.tackle.golden = true
        check(A:CastValue() == cast * 2, "angler long game: a Golden Lure doubles a cast")
        g.tackle = {}
        check(A:FrenzyMult() == 7, "angler long game: (a frenzy is seven times)")
        g.tackle.siren = true
        check(A:FrenzyMult() == 14, "angler long game: Siren Song doubles a frenzy")
        g.tackle = {}
        A.Random = function() return 0.5 end
        A.school, A.schoolAt, g.t, g.fish = { kind = "haul", till = t0 + 50 }, nil, t0, 0
        A:CatchSchool(t0)
        local plain = g.fish
        g.tackle.nets = true
        A.school, g.fish, g.t = { kind = "haul", till = t0 + 50 }, 0, t0
        A:CatchSchool(t0)
        check(plain > 0 and near(g.fish, plain * 2), "angler long game: Bigger Nets doubles a lucky haul")
        A.Random = realRandom
        g.schools = 0
        g.tackle, g.fish = {}, 0
        -- the dear perks
        check(#A.PERKS == 12 and A.PERK.call[4] == 1000 and A.PERK.friends[4] == 50, "angler long game: five more perks, up to a thousand pearls")
        g.own = {}
        g.perks = { friends = true }
        A:Outfit()
        check(A:Owned(3) == 10 and A:Owned(4) == 10 and A:Owned(1) == 0, "angler long game: Old Friends brings 10 Rowboats and 10 Trawlers")
        g.own, g.perks = { kraken = 1 }, {}
        local c0, p5 = A:CastValue(), A:Price(1, 5)
        g.perks = { ghooks = true }
        check(A:CastValue() == c0 * 3 and A.GHOOKS == 3, "angler long game: Golden Hooks makes a cast three times")
        -- a cast carries the bonuses once, however many pearls there are (twice, it snowballed)
        g.perks, g.own, g.tackle, g.trophies = {}, { kraken = 1 }, {}, {}
        g.earned = 0
        local plainCast, plainRate = A:CastValue(), A:Rate()
        g.earned = 100
        check(near(A:Bonus(), 6) and near(A:Rate(), plainRate * 6) and near(A:CastValue(), plainCast * 6) and near(A:CastValue() / A:Rate(), A.CAST_SHARE),
            "angler long game: a hundred pearls make a cast six times, as they do the crew (not thirty-six)")
        g.earned = 0
        g.perks = { wright = true }
        check(A:Price(1, 5) == math.floor(15 * 1.13 ^ 5 + 0.5) and A:Price(1, 5) < p5 and A:Price(1, 0) == 15, "angler long game: Shipwright slows how fast crew gets dearer")
        g.perks = { call = true }
        check(A:Each(12) == base * 2, "angler long game: Call of the Deep doubles every crew")
        g.perks, g.trophies = { room = true }, { life3 = true, life5 = true }
        check(near(A:Bonus(), 1.04), "angler long game: Trophy Room makes a trophy 2%")
        g.perks = {}
        check(near(A:Bonus(), 1.02), "angler long game: (1% without it)")
        check(A.RankOf(999) == "Admiral" and A.RankOf(1000) == "Sea Lord" and A.RankOf(10000) == "Tide King", "angler long game: two ranks past Admiral")
        check(A.Short(1.5e21) == "1.50Sx" and A.Short(2e24) == "2.00Sp" and A.Short(3e27) == "3.00Oc" and A.Short(4e30) == "4.00No" and A.Short(5e33) == "5.00Dc",
            "angler long game: numbers past a quintillion have names")
        g.own, g.tackle, g.fish, g.perks, g.earned, g.trophies = keep[1], keep[2], keep[3], keep[4], keep[5], keep[6]
    end

    -- schools of fish
    g = fresh()
    A.Random = function() return 0 end
    g.own = { rod = 10 }
    check(A:Watch(t0) == nil and A.schoolAt == t0 + 120, "angler schools: the first is a couple of minutes off")
    check(A:Watch(t0 + 119) == nil, "angler schools: (not before)")
    local school = A:Watch(t0 + 120)
    check(school and school.kind == "frenzy" and school.till == t0 + 120 + A.SCHOOL_SHOWS, "angler schools: then one shows, for a few seconds")
    check(A:CatchSchool(t0 + 120 + A.SCHOOL_SHOWS) == nil and g.schools == 0, "angler schools: too late and it's gone")
    check(A:Watch(t0 + 120 + A.SCHOOL_SHOWS) == nil and A.school == nil and A.schoolAt == t0 + 135 + 120, "angler schools: a missed one swims off, and the next is drawn")
    school = A:Watch(t0 + 255)
    g.t = t0 + 255
    local said = A:CatchSchool(t0 + 256)
    check(said == "Feeding frenzy! 7x fish for 30 seconds." and g.schools == 1 and A.school == nil
        and A:Buff("frenzy", t0 + 256) and not A:Buff("frenzy", t0 + 286) and A.schoolAt == t0 + 256 + 120, "angler schools: a frenzy is seven times the catch for half a minute")
    local base = A:Rate()
    g.t = t0 + 256
    gain = A:Settle(t0 + 266)
    check(near(gain, base * 10 * 7), "angler schools: (the catch during it)")
    gain = A:Settle(t0 + 296)
    check(near(gain, base * (20 * 7 + 10)), "angler schools: (and only for as long as it lasts)")
    A.Random = function() return 0.5 end
    A.schoolAt, A.buff = t0 + 300, nil
    school = A:Watch(t0 + 300)
    local before = g.fish
    g.t = t0 + 300
    said = A:CatchSchool(t0 + 300)
    check(school.kind == "haul" and near(g.fish - before, A:Rate() * A.HAUL) and said:find("Lucky haul!", 1, true), "angler schools: a haul is ten minutes of catch at once")
    A.Random = function() return 0.99 end
    A.schoolAt = t0 + 400
    school = A:Watch(t0 + 400)
    local one = A:CastValue()
    said = A:CatchSchool(t0 + 400)
    check(school.kind == "spree" and A:Buff("spree", t0 + 400) and said:find("Casting spree", 1, true), "angler schools: or a casting spree")
    g.t = ns.Now()
    A.buff = { kind = "spree", from = ns.Now(), till = ns.Now() + 20 }
    check(A:CastValue() == one * A.SPREE, "angler schools: casts land twenty times as much while it lasts")
    A.buff = nil
    g.own = {}
    A.schoolAt = t0
    check(A:Watch(t0 + 5) == nil, "angler schools: no school before there's a crew to feed")
    g.own = { rod = 10 }
    A.Random = function() return 0 end
    g.tackle.spotter = true
    check(A:NextSchoolIn() == 60, "angler schools: a Spotter halves the wait")
    g.tackle.chum = true
    A.schoolAt = t0 + 500
    A:Watch(t0 + 500)
    said = A:CatchSchool(t0 + 500)
    check(A.buff.till == t0 + 560 and said:find("60 seconds", 1, true), "angler schools: Chum doubles a frenzy's length")
    A.Random = realRandom

    -- trophies: a percent each, for good
    g = fresh()
    check(#A:Award() == 0 and A:TrophyCount() == 0, "angler trophies: none to begin with")
    g.life, g.casts, g.own = 1000, 100, { rod = 10 }
    local won = A:Award()
    table.sort(won)
    check(#won == 3 and won[1] == "First Catch" and won[2] == "Sore Arm" and won[3] == "Tackle Box" and A:TrophyCount() == 3 and #A:Award() == 0,
        "angler trophies: earned as their goals are met, once")
    check(near(A:Bonus(), 1.03) and near(A:Rate(), 10 * 0.2 * 2 * 1.03), "angler trophies: each is 1% more fish")
    g.own = { hunter = 1, net = 100 }
    g.schools, g.voyages, g.earned, g.perks = 100, 5, 10, { start = true }
    g.life, g.casts = 1e11, 10000
    A:Award()
    check(A:TrophyCount() == 19 and #A.TROPHIES == 34 and not g.trophies.life13 and not g.trophies.tackleall and not g.trophies.perkall,
        "angler trophies: the first nineteen can be earned in an evening; fifteen more take the long game")
    do
        local keepTackle, keepPerks = g.tackle, g.perks
        g.own = { hunter = 1, net = 200, kraken = 1, rift = 1 }
        g.schools, g.voyages, g.earned, g.life, g.casts = 500, 100, 1000, 1e18, 100000
        g.tackle, g.perks = {}, {}
        for _, tk in ipairs(A.TACKLE) do g.tackle[tk[1]] = true end
        for _, k in ipairs(A.PERKS) do g.perks[k[1]] = true end
        local won = A:Award()
        check(#won == 15 and A:TrophyCount() == #A.TROPHIES, "angler trophies: all 34 can be earned")
        g.tackle.rift3 = nil
        g.trophies.tackleall = nil
        check(#A:Award() == 0, "angler trophies: (every piece of tackle means every one)")
        g.tackle, g.perks = keepTackle, keepPerks
        g.own = { hunter = 1, net = 100 }
        g.schools, g.voyages, g.earned, g.life, g.casts = 100, 5, 10, 1e11, 10000
    end
    local keys = {}
    for _, t in ipairs(A.TROPHIES) do keys[t[1]] = (keys[t[1]] or 0) + 1 end
    local unique = true
    for _, c in pairs(keys) do if c ~= 1 then unique = false end end
    check(unique, "angler trophies: (each its own)")

    -- prestige: pearls, perks, rank
    g = fresh()
    -- (0.20.2, Jake: "the pearls scaling in angler is wayyyy too overpowered": a fifth root of the fish caught in ALL, where it was a cube root of each voyage's)
    check(A.Pearls(999999) == 0 and A.Pearls(1000000) == 1 and A.Pearls(31999999) == 1 and A.Pearls(32000000) == 2 and A.Pearls(243e6) == 3 and A.Pearls(1e11) == 10
        and A.Pearls(7e14) == 58 and A.Pearls(-5) == 0 and A.Pearls(nil) == 0 and A.PearlAt(1) == 1000000 and A.PearlAt(3) == 243000000 and A.PEARL_ROOT == 5,
        "angler prestige: a million fish in all is one pearl, 32 million two, 243 million three, and a twelve-hour voyage's 700 trillion is 58 (not 888)")
    g.own, g.fish, g.total, g.tackle, g.t = { rod = 3 }, 500, 500, { hooks = true }, ns.Now()
    check(A:Sell() == false and g.fish == 500 and A:Owned(1) == 3, "angler prestige: a voyage too small to earn a pearl can't be sold")
    g.total, g.life = 32000000, 32000000
    check(A:PearlsNow() == 2, "angler prestige: (32 million fish in all are worth two)")
    A.buff = { kind = "frenzy", from = ns.Now(), till = ns.Now() + 30 }
    check(A:Sell() == 2 and g.pearls == 2 and g.earned == 2 and g.fish == 0 and g.total == 0 and A:Owned(1) == 0 and not A:Has("hooks")
        and g.life == 32000000 and g.voyages == 1 and A.buff == nil, "angler prestige: selling starts the voyage over (crew, tackle), keeps the pearls")
    -- selling again pays only for new ground: the fish caught in all, less the pearls already earned
    g.total, g.life = 32000000, 64000000
    check(A:PearlsNow() == 0 and A:Sell() == false and g.total == 32000000 and g.voyages == 1,
        "angler prestige: a second voyage as long as the first earns nothing more (it did, and that was the snowball)")
    g.life = 243000000
    check(A:PearlsNow() == 1 and A:Sell() == 1 and g.earned == 3 and g.pearls == 3 and g.life == 243000000, "angler prestige: the third pearl comes at 243 million in all")
    g.earned, g.pearls, g.voyages = 2, 2, 1
    g.own = { rod = 1 }
    check(near(A:Bonus(), 1.1) and near(A:Rate(), 0.2 * 1.1) and near(A:CastValue(), 1.1) and A.PEARL_BONUS == 0.05,
        "angler prestige: each pearl earned is 5% more of everything (10% until 0.20.2: too strong)")
    check(A:Rank() == "Mate", "angler prestige: a pearl makes a Mate of a Deckhand")
    g.earned = 0
    check(A:Rank() == "Deckhand", "angler prestige: (who starts as one)")
    g.earned = 250
    check(A:Rank() == "Admiral", "angler prestige: and 200 an Admiral")
    -- perks: bought with pearls in hand, kept for good; the bonus is from pearls EARNED
    g.earned, g.pearls, g.own = 2, 2, {}
    check(A:BuyPerk("legs") == false and A:BuyPerk("nonsense") == false, "angler prestige: a perk costs pearls")
    check(A:BuyPerk("start") == true and g.pearls == 0 and g.earned == 2 and A:Perk("start") and near(A:Bonus(), 1.1) and A:Owned(1) == 25 and A:Owned(2) == 10
        and A:Owned(3) == 0 and A:BuyPerk("start") == false and A.PERK.start[3]:find("25 Fishing Rods and 10 Cast Nets", 1, true),
        "angler prestige: Head Start is 25 rods and 10 nets now and every voyage, and spending pearls keeps their bonus")
    g.own = { rod = 40 }
    A:Outfit()
    check(A:Owned(1) == 40 and A:Owned(2) == 10, "angler prestige: (it never takes crew away)")
    g.own = { rod = 25, net = 10 }
    g.pearls = 5000
    for _, k in ipairs(A.PERKS) do A:BuyPerk(k[1]) end
    local spent = 0
    for _, k in ipairs(A.PERKS) do if k[1] ~= "start" then spent = spent + k[4] end end
    -- (the five dear ones have their own checks above: these are about the first seven)
    for _, key in ipairs({ "friends", "ghooks", "room", "wright", "call" }) do g.perks[key] = nil end
    g.own.boat, g.own.trawl = nil, nil
    check(g.pearls == 5000 - spent and A:Has("hooks") and A:Has("barbs") and A:Has("charts") and not A:Has("hold"), "angler prestige: Sea Legs brings three pieces of tackle aboard")
    check(A:TackleCost("hold") == 12500 and A:TackleCost("sonar") == 500000 and A:TackleCost("nonsense") == nil, "angler prestige: and halves what the rest costs")
    g.fish = 12500
    check(A:BuyTackle("hold") == true and g.fish == 0 and A:BuyTackle("lanterns") == false, "angler prestige: (that's what is paid)")
    g.tackle.hold = nil
    check(A:Price(1, 0) == math.floor(15 * 0.75 + 0.5) and A:FrenzyMult() == 15 and A:PearlBonus() == 0.08 and A:AwayRate() == 0.75 and A:AwayCap() == 16 * 3600,
        "angler prestige: cheaper crew, a bigger frenzy, brighter pearls, and a crew that fishes faster and twice as long while away")
    g.tackle.cold = true
    check(A:AwayCap() == 48 * 3600, "angler prestige: (twice as long as the hold allows, whatever the hold)")
    g.tackle.cold = nil
    do
        local keep = g.perks
        g.perks = {}
        A.Random = function() return 0.5 end
        local plain = A:NextSchoolIn()
        local cost = A:TackleCost("hold")
        g.perks = keep
        check(near(A:NextSchoolIn(), plain / 1.5) and cost == 25000 and A:AwayCap() == 2 * 8 * 3600, "angler prestige: Keen Lookout brings schools half again as often")
        g.tackle.spotter = true
        check(near(A:NextSchoolIn(), plain / 3), "angler prestige: (on top of a Spotter)")
        g.tackle.spotter = nil
        A.Random = realRandom
    end
    g.tackle.shift = true
    check(A:AwayRate() == 1, "angler prestige: (never faster than full speed)")
    A.Random = function() return 0 end
    A.school, A.schoolAt = nil, t0
    g.own = { rod = 10 }
    check(A:Watch(t0).till == t0 + 2 * A.SCHOOL_SHOWS, "angler prestige: Keen Lookout keeps a school twice as long")
    check(A:CatchSchool(t0):find("15x fish", 1, true), "angler prestige: (and the frenzy says fifteen times)")
    A.Random = realRandom
    g.total, g.life = 1000000, A.PearlAt(g.earned + 1)
    check(A:Sell() == 1, "angler prestige: (a pearl's worth of new fish)")
    check(A:Owned(1) == 25 and A:Owned(2) == 10 and A:Has("hooks") and A:Has("barbs") and A:Has("charts") and not A:Has("shift") and A:Perk("bulk"),
        "angler prestige: perks outlast a voyage, and outfit the next")
    for _, k in ipairs(A.PERKS) do check(#k[3] <= 58, "angler prestige: " .. k[2] .. "'s line fits its row") end
    -- an old save from before perks: pearls in hand count as earned
    ns.db.games.angler = { fish = 0, total = 0, life = 243000000, own = {}, pearls = 3, t = ns.Now(), wipe = A.WIPE }
    check(A.Saved().earned == 3 and A.Saved().pearls == 3 and near(A:Bonus(), 1.15), "angler prestige: a save from before perks keeps its pearls' worth")
    -- the wipe (Jake: "also, wipe everyone's score", and all of it): a save from before it starts from nothing
    ns.db.games.angler = { fish = 5e9, total = 6e9, life = 7e12, own = { rod = 80, kraken = 3 }, tackle = { hooks = true }, pearls = 40, earned = 90,
        perks = { start = true, call = true }, trophies = { life3 = true, life5 = true }, casts = 900, schools = 12, voyages = 4, rule = 2, t = ns.Now() - 500 }
    A.wiped = nil
    local w = A.Saved()
    check(w.fish == 0 and w.total == 0 and w.life == 0 and next(w.own) == nil and next(w.tackle) == nil and w.pearls == 0 and w.earned == 0 and next(w.perks) == nil
        and next(w.trophies) == nil and w.casts == 0 and w.schools == 0 and w.voyages == 0 and w.wipe == A.WIPE and A.WIPE == 1 and ns.db.games.angler == w,
        "angler wipe: a save from before the wipe starts again from nothing: fish, crew, tackle, pearls, perks and trophies")
    check(A.wiped == true and A:Rate() == 0 and A:Bonus() == 1 and A:Rank() == "Deckhand" and A:PearlsNow() == 0, "angler wipe: (and is told so)")
    w.fish, w.life = 50, 50
    check(A.Saved() == w and A.Saved().fish == 50, "angler wipe: once: what's caught afterwards is kept")
    A.wiped = nil
    ns.db.games.angler = { fish = 0, total = 0, life = 0, own = {}, pearls = 0, t = ns.Now() }
    check(A.Saved().wipe == A.WIPE and A.wiped == nil, "angler wipe: (someone with nothing to lose isn't told anything)")
    ns.db.games.angler = nil
    check(A.Saved().wipe == A.WIPE and A.wiped == nil, "angler wipe: (nor is someone new)")
    -- a save from the first pearl rule (0.20.0, 0.20.1): hundreds of pearls for fish now worth three
    ns.db.games.angler = { fish = 5, total = 9, life = 1e9, own = { rod = 2 }, pearls = 100, earned = 500, perks = { start = true, legs = true }, t = ns.Now(), wipe = A.WIPE }
    local old = A.Saved()
    check(A.Pearls(1e9) == 3 and old.earned == 3 and old.pearls == 0 and old.perks.start and old.perks.legs and old.rule == A.PEARL_RULE and old.life == 1e9 and old.own.rod == 2,
        "angler prestige: a save from the first rule keeps the pearls its fish are worth now, and every perk it bought")
    old.earned, old.pearls = 50, 40
    check(A.Saved().earned == 50 and A.Saved().pearls == 40, "angler prestige: (once: it isn't done again)")
    ns.db.games.angler = { fish = 0, total = 0, life = 1e11, own = {}, pearls = 4, earned = 6, t = ns.Now(), wipe = A.WIPE }
    check(A.Saved().earned == 6 and A.Saved().pearls == 4, "angler prestige: (a save with no more than its fish are worth is left alone)")
    ns.db.games.angler = { fish = 0, total = 0, life = 1e11, own = {}, pearls = 30, earned = 40, t = ns.Now(), wipe = A.WIPE }
    check(A.Saved().earned == 10 and A.Saved().pearls == 0, "angler prestige: (what was spent stays spent: 10 fair, 10 spent, none in hand)")
    ns.db.games.angler = { fish = 0, total = 0, life = 1e11, own = {}, pearls = 38, earned = 40, t = ns.Now(), wipe = A.WIPE }
    check(A.Saved().earned == 10 and A.Saved().pearls == 8, "angler prestige: (and what wasn't is still in hand)")

    -- the screen
    g = fresh()
    SlashCmdList.POGRAID("angler")
    local last = Games.MODES[#Games.MODES]
    check(Games.mode == "angler" and Games.views.angler:IsShown() and not Games.views.lode:IsShown() and last.key == "angler" and last.label == "Angler"
        and Games.MODES[6].key == "duels", "angler: /pog angler opens its tab, the last on Games")
    local crew, side, rows, tabs = A.crew, A.side, A.rows, A.tabs
    local pl, pt = STUB.rect(Games.page)
    local cl, ct, cw, ch = STUB.rect(crew)
    local sl, st, sw, sh = STUB.rect(side)
    check(near(cl - pl, 12) and cw == 560 and near(sl - (cl + cw), 8) and near(sl + sw, pl + 890) and near(st, ct) and sh == ch
        and near(pt - (ct - ch), ns.PAGE_H - 12), "angler layout: the list and the catch fill the page side by side")
    local r1l, r1t, r1w = STUB.rect(rows[1])
    local _, r2t = STUB.rect(rows[2])
    local _, r6t, _, r6h = STUB.rect(rows[6])
    local bl2, _, bw2 = STUB.rect(rows[1].buy)
    check(#rows == 6 and near(r1l - cl, 10) and near(cl + cw - (r1l + r1w), 10) and near(r1t - r2t, A.layout.ROW_H + A.layout.ROW_GAP)
        and r6t - r6h >= ct - ch + 4 and near(r1l + r1w - (bl2 + bw2), 12), "angler layout: six rows inside the card, each with its button at the right")
    local t1l, t1t, tw = STUB.rect(tabs[1])
    local t2l = STUB.rect(tabs[2])
    local t4l = STUB.rect(tabs[5])
    local ql, qt, qw = STUB.rect(A.qtyBtn)
    check(#tabs == 5 and tabs[5].label:GetText() == "Guild" and near(t1l - cl, 12) and near(t2l - (t1l + tw), A.layout.TAB_GAP) and near(ql + qw, cl + cw - 12) and near(qt, t1t) and t4l + tw < ql
        and tabs[1].label:GetText() == "Crew" and tabs[3].label:GetText() == "Perks", "angler layout: Crew, Tackle, Perks and Trophies along the top, Buy at the right")
    -- crew
    g.own, g.fish, g.total, g.t = { rod = 10 }, 100, 100, ns.Now()
    A.tab, A.qty, A.offset = "crew", 1, 0
    A:Refresh()
    g.trophies = {}
    A:Refresh()
    check(rows[1].name:GetText() == "Fishing Rod" and rows[1].owned:GetText() == "x10" and rows[1].rate:GetText() == "0.4 fish/sec each"
        and rows[1].next:GetText() == "Doubles at 25" and rows[1].buy.label:GetText() == A.Short(A:Cost(1))
        and rows[2].owned:GetText() == "" and rows[2].buy.label:GetText() == "120" and rows[6]:IsShown(), "angler: a crew row says what you own, what each catches and what the next costs")
    g.trophies = {}
    check(rows[1].buy:IsEnabled() and not rows[2].buy:IsEnabled() and side.fish:GetText() == "100" and side.pearls:GetText() == "none yet"
        and not side.sell:IsEnabled() and side.pearlHint:GetText():find("Your next pearl comes at 1.00M fish all-time. You're at", 1, true) and side.rank:GetText() == "Deckhand"
        and A.qtyBtn:IsShown() and A.qtyBtn.label:GetText() == "Buy 1" and not A.summary:IsShown() and tabs[1].selected and not tabs[2].selected,
        "angler: what you can afford is lit, and the card says your rank and how far the first pearl is")
    STUB.Script(rows[1].buy, "OnClick")
    check(A:Owned(1) == 11 and g.fish < 100, "angler: the button buys one")
    STUB.Script(A.qtyBtn, "OnClick")
    g.fish = 100000
    A:Refresh()
    check(A.qty == 10 and A.qtyBtn.label:GetText() == "Buy 10" and rows[1].buy.label:GetText() == "10 for " .. A.Short(A:Cost(1, 10)), "angler: Buy 10 prices ten")
    STUB.Script(rows[1].buy, "OnClick")
    check(A:Owned(1) == 21, "angler: and buys ten")
    STUB.Script(A.qtyBtn, "OnClick")
    g.fish = 200
    A:Refresh()
    local can = A:Affordable(2)
    check(A.qty == "max" and A.qtyBtn.label:GetText() == "Buy max" and can == 1 and rows[2].buy.label:GetText() == A.Short(A:Cost(2, 1)) and rows[2].buy:IsEnabled()
        and not rows[3].buy:IsEnabled(), "angler: Buy max prices as many as you can afford (one at least, to show what's next)")
    STUB.Script(A.qtyBtn, "OnClick")
    check(A.qty == 1, "angler: (and back to one)")
    -- the wheel reaches the last two kinds
    for _ = 1, 12 do STUB.Script(crew, "OnMouseWheel", -1) end
    check(A.offset == #A.CREW - 6 and rows[6].name:GetText() == "Abyssal Rift" and rows[1].name:GetText() == "Goblin Submarine" and rows[6].buy.label:GetText() == "18.00Q",
        "angler: the wheel scrolls to the biggest crew, and stops")
    for _ = 1, 12 do STUB.Script(crew, "OnMouseWheel", 1) end
    check(A.offset == 0, "angler: (and back)")
    -- casting
    g.own, g.fish, g.tackle, g.trophies = { rod = 1 }, 0, {}, {}
    STUB.Script(side.cast, "OnClick")
    check(near(g.fish, 1) and side.note:GetText() == "+1", "angler: Cast lands a fish and says so")
    -- tackle tab
    g.fish = 150
    STUB.Script(tabs[2], "OnClick")
    check(A.tab == "tackle" and tabs[2].selected and not A.qtyBtn:IsShown() and A.summary:IsShown() and A.summary:GetText() == "Resets when you sell"
        and rows[1].name:GetText() == "Sharp Hooks" and rows[1].rate:GetText() == "Casts catch 2x." and rows[1].buy.label:GetText() == "100"
        and rows[1].buy:IsEnabled() and rows[2].name:GetText() == "Better Fishing Rod" and rows[2].buy.label:GetText() == "600" and rows[3].name:GetText() == "Better Cast Net"
        and rows[4].name:GetText() == "Barbed Hooks" and not rows[2].buy:IsEnabled() and rows[1].owned:GetText() == "",
        "angler: the Tackle tab lists what's for sale, cheapest first")
    STUB.Script(rows[1].buy, "OnClick")
    check(A:Has("hooks") and rows[1].name:GetText() == "Better Fishing Rod", "angler: buying one puts it aboard")
    for _ = 1, 60 do STUB.Script(crew, "OnMouseWheel", -1) end
    check(rows[6].name:GetText() == "Sharp Hooks" and rows[6].tag:GetText() == "Owned" and not rows[6].buy:IsShown() and rows[6]:GetAlpha() < 1,
        "angler: (it goes to the bottom of the list, marked)")
    -- perks tab
    g.pearls, g.earned = 3, 3
    STUB.Script(tabs[3], "OnClick")
    check(A.tab == "perks" and A.offset == 0 and A.summary:GetText() == "3 pearls to spend" and rows[1].name:GetText() == "Head Start"
        and rows[1].buy.label:GetText() == "2 pearls" and rows[1].buy:IsEnabled() and not rows[2].buy:IsEnabled() and rows[1]:GetAlpha() == 1,
        "angler: the Perks tab lists what pearls buy")
    STUB.Script(rows[1].buy, "OnClick")
    check(A:Perk("start") and g.pearls == 1 and A.summary:GetText() == "1 pearl to spend" and rows[1].tag:GetText() == "Yours forever" and not rows[1].buy:IsShown()
        and side.pearls:GetText() == "3 earned  (+15%)" and side.rank:GetText() == "Mate", "angler: a perk bought is yours, and the pearls earned still count")
    -- trophies tab
    g.trophies = {}
    g.life, g.casts = 1000, 0
    STUB.sounds = {}
    STUB.Script(tabs[4], "OnClick")
    check(A.tab == "trophies" and A.summary:GetText() == ("%d of 34, +%d%% fish"):format(A:TrophyCount(), A:TrophyCount()) and A:TrophyCount() >= 1 and rows[1].name:GetText() == "First Catch" and rows[1].tag:GetText() == "+1%"
        and rows[2].tag:GetText() == "" and rows[2]:GetAlpha() < 1 and not rows[1].buy:IsShown() and side.note:GetText():find("Trophy: First Catch", 1, true)
        and STUB.sounds[#STUB.sounds] == SOUNDKIT.IG_QUEST_LIST_COMPLETE, "angler: a trophy is called out when it's earned, and the Trophies tab shows them")
    STUB.Script(tabs[1], "OnClick")
    -- a school on the page
    A.Random = function() return 0 end
    g.own, g.tackle, g.t = { rod = 10 }, {}, ns.Now()
    A.school, A.buff, A.schoolAt = nil, nil, ns.Now()
    A.note = nil
    check(not side.school:IsShown() and not side.buff:IsShown(), "angler: no school most of the time")
    STUB.Script(crew, "OnUpdate", 1.1)
    check(side.school:IsShown() and side.school.label:GetText() == "School of fish! Grab it", "angler: a school shows as a button while the page is up")
    STUB.Script(side.school, "OnClick")
    check(not side.school:IsShown() and side.buff:IsShown() and side.buff:GetText() == "Feeding frenzy: 30s" and side.note:GetText():find("Feeding frenzy!", 1, true)
        and side.rate:GetText() == per and true or side.rate:GetText():find("/sec", 1, true) ~= nil, "angler: clicking it starts the frenzy, with its time left")
    check(side.rate:GetText() == ("%.1f/sec"):format(A:Rate() * 7) or side.rate:GetText() == A.Short(A:Rate() * 7) .. "/sec", "angler: (and the catch shown is the frenzied one)")
    A.buff, A.school = nil, nil
    A.Random = realRandom
    -- back after a while
    g.t = ns.Now() - 3600
    A.note = nil
    A:Refresh()
    check(side.note:GetText():find("while you were gone", 1, true) and g.t == ns.Now(), "angler: coming back says what the crew caught")
    local before2 = g.fish
    g.t = ns.Now() - 10
    A.schoolAt = ns.Now() + 9999
    STUB.Script(crew, "OnUpdate", 0.5)
    check(g.fish == before2, "angler: (the page doesn't count every frame)")
    STUB.Script(crew, "OnUpdate", 0.6)
    check(g.fish > before2, "angler: the page counts the catch on once a second")
    -- selling
    g.total, g.life, g.t = 8000000, A.PearlAt(g.earned + 2), ns.Now()
    A:Refresh()
    check(side.sell:IsEnabled() and side.pearlHint:GetText():find("Sell now for 2 pearls. The next comes at " .. A.Short(A.PearlAt(g.earned + 3)) .. " fish all-time.", 1, true),
        "angler: with pearls to earn, Sell the catch lights up and says where the next one is")
    local had = g.earned
    STUB.Script(side.sell, "OnClick")
    check(g.earned == had and side.sell.armed, "angler: selling wants a second click")
    STUB.Script(side.sell, "OnClick")
    check(g.earned == had + 2 and g.total == 0 and A:Owned(1) == 25 and A:Owned(2) == 10 and side.note:GetText() == "Sold for 2 pearls. Back out you go.",
        "angler: and then starts the voyage over (with Head Start's rods)")

    -- the guild's board (Jake: "also a leaderboard")
    do
        local Sync = ns.Sync
        local me = Sync:Me()
        local store = Sync:Store("anglers")
        check(Sync:GuildName() ~= nil and type(store) == "table" and Sync.collections.anglers.code == "x" and Sync.collections.angler == nil, "angler board: a collection of its own (a new one since the wipe: the old board is left behind)")
        for k in pairs(store) do store[k] = nil end
        g = fresh()
        g.life = 999
        check(A:Publish() == false and store[me] == nil, "angler board: nobody's on it before a thousand fish")
        g.life = 5000.7
        check(A:Publish() == true and store[me].life == 5000 and store[me].earned == 0 and store[me].author == me and store[me].id == me,
            "angler board: then our lifetime catch and pearls go to the guild, in whole fish")
        check(A:Publish() == false and A:Publish(true) == false, "angler board: nothing new, nothing sent")
        g.life = 9000
        check(A:Publish() == false and store[me].life == 5000, "angler board: not more often than every quarter of an hour")
        check(A:Publish(true) == true and store[me].life == 9000, "angler board: (a voyage sold goes out at once)")
        g.life = 12000
        store[me].t = ns.Now() - A.PUBLISH_EVERY
        check(A:Publish() == true and store[me].life == 12000, "angler board: and again once the quarter of an hour is up")
        g.life, g.earned = 123456789012345678901, 7
        local sent = store[me]
        check(A:Publish(true) == true and store[me].life == 1.23456789012e20 and tonumber(ns.Sync.Escape(store[me].life)) == store[me].life
            and Sync.collections.anglers.valid({ id = me, author = me, by = me, life = store[me].life, earned = 7 }), "angler board: a huge catch is kept to twelve figures, which is what goes over the wire")
        g.life = 1e80
        check(A:Publish(true) == true and store[me].life == A.BOARD_MAX / 10 and store[me].earned == 7, "angler board: a silly number is capped")
        A.share = false
        g.earned = 8
        check(A:Publish(true) == false and store[me].earned == 7, "angler board: sharing can be switched off")
        A.share = true
        local valid = Sync.collections.anglers.valid
        local function rec(over)
            local r = { id = "Ann-Realm", author = "Ann-Realm", by = "Ann-Realm", life = 5000, earned = 2 }
            for k, v in pairs(over or {}) do r[k] = v end
            return r
        end
        check(valid(rec()) and not valid(rec({ by = "Bob-Realm" })) and not valid(rec({ id = "Bob-Realm" })) and not valid(rec({ life = -1 }))
            and not valid(rec({ life = 1.5 })) and not valid(rec({ life = A.BOARD_MAX })) and not valid(rec({ earned = -1 }))
            and not valid(rec({ earned = 0.5 })) and not valid(rec({ earned = 1e6 })), "angler board: only your own record, with whole, sane numbers")
        local isOwn = false
        for _, name in ipairs(Sync.OWN) do if name == "anglers" then isOwn = true end end
        check(isOwn, "angler board: the record follows a renamed character")
        store["Ann-Realm"] = { id = "Ann-Realm", author = "Ann-Realm", life = 9e9, earned = 52, t = 1 }
        store["Bob-Realm"] = { id = "Bob-Realm", author = "Bob-Realm", life = 9e9, earned = 0, t = 1 }
        store["Cy-Realm"] = { id = "Cy-Realm", author = "Cy-Realm", life = 1e16, earned = 0, t = 1, deleted = true }
        g.life, g.earned = 2000, 1
        A:Publish(true)
        local lb = A:Leaderboard()
        check(#lb == 3 and lb[1].author == "Ann-Realm" and lb[2].author == "Bob-Realm" and lb[3].author == me, "angler board: most fish ever first (names break a tie), the deleted left out")
        check(A.RankOf(0) == "Deckhand" and A.RankOf(1) == "Mate" and A.RankOf(52) == "Captain" and A.RankOf(200) == "Admiral" and A.RankOf(nil) == "Deckhand"
            and A:Rank() == "Mate", "angler board: anyone's rank comes from their pearls")
        -- its tab
        ns.Editor:ShowTab("games")
        Games:SetMode("angler")
        STUB.Script(tabs[5], "OnClick")
        check(A.tab == "guild" and tabs[5].selected and rows[1]:IsShown() and rows[1].name:GetText() == "1. Ann" and rows[1].rate:GetText() == "Captain, 52 pearls"
            and rows[1].tag:GetText() == "9.00B fish" and rows[1].owned:GetText() == "" and not rows[1].buy:IsShown() and rows[3].owned:GetText() == "you"
            and rows[3].rate:GetText() == "Mate, 1 pearl" and rows[3].tag:GetText() == "2,000 fish" and not rows[4]:IsShown()
            and A.summary:IsShown() and A.summary:GetText() == "Most fish ever" and not A.qtyBtn:IsShown() and not A.empty:IsShown(),
            "angler board: the Guild tab lists everyone, with rank, pearls and fish")
        check(rows[1].icon:GetTexture() ~= rows[2].icon:GetTexture(), "angler board: (the leader has a pearl for a picture)")
        for k in pairs(store) do store[k] = nil end
        A:Refresh()
        check(not rows[1]:IsShown() and A.empty:IsShown() and A.empty:GetText():find("Catch 1,000 fish", 1, true), "angler board: an empty board says how to get on it")
        STUB.Script(tabs[1], "OnClick")
        check(not A.empty:IsShown() and rows[1]:IsShown(), "angler board: (only on its own tab)")
        -- the page tells the guild as it goes, and when a voyage is sold
        g = fresh()
        g.life, g.total, g.t = 5e6, 1e6, ns.Now()
        STUB.Script(crew, "OnUpdate", 1.1)
        check(store[me] and store[me].life >= 5e6 and store[me].earned == 0, "angler board: the page publishes as it counts")
        STUB.Script(side.sell, "OnClick")
        STUB.Script(side.sell, "OnClick")
        check(store[me].earned == 1, "angler board: selling publishes the pearl at once")
        for k in pairs(store) do store[k] = nil end
    end

    -- the wipe is said on the page, once
    do
        ns.db.games.angler = { fish = 10, total = 10, life = 5e8, own = { rod = 4 }, pearls = 9, earned = 9, t = ns.Now() }
        A.wiped, A.note = nil, nil
        ns.Editor:ShowTab("games")
        Games:SetMode("angler")
        A:Refresh()
        check(side.note:GetText():find("Angler was reset for everyone", 1, true) and side.fish:GetText() == "0" and side.pearls:GetText() == "none yet" and A.wiped == nil,
            "angler wipe: the page says Angler was reset, to someone who had a save")
        A.note = nil
        A:Refresh()
        check(side.note:GetText() == "", "angler wipe: (once)")
    end

    -- the pop-out (Jake: "a pop out menu that we can click to get fish without the addon open")
    do
        g = fresh()
        check(A.pop == nil and side.pop.label:GetText() == "Pop out", "angler pop-out: built when first asked for")
        A:Refresh()
        SlashCmdList.POGRAID("fish")
        local pop = A.pop
        check(pop ~= nil and pop:IsShown() and pop:GetParent() == UIParent and pop.title == nil and #pop.rows == 5
            and pop.fish:GetText() == "0" and pop.rate:GetText() == "0.0/sec" and not pop.school:IsShown() and not pop.buff:IsShown(),
            "angler pop-out: /pog fish opens a small window of its own")
        local pl, pt, pw, ph = STUB.rect(pop)
        local cl, ct, cw = STUB.rect(pop.cast)
        local r1l, r1t, r1w = STUB.rect(pop.rows[1])
        local r5l, r5t, _, r5h = STUB.rect(pop.rows[5])
        local _, ft, _, fh = STUB.rect(pop.fish)
        local fl, _, fw = STUB.rect(pop.fish)
        local _, ct2, _, ch2 = STUB.rect(pop.cast)
        local _, rt, _, rh = STUB.rect(pop.rate)
        -- 0.20.0, second go (Jake: "it looks clunky"): a slim card with no title bar, Cast at the left, the count beside it
        do
            local L = A.layout
            local xl, xt, xw, xh = STUB.rect(pop.close)
            local ml, mt, mw = STUB.rect(pop.big)
            local sl, st, sw = STUB.rect(pop.shop)
            check(near(pw, L.POP_W) and near(pw, 220) and near(ph, A.PopHeight(true)) and near(cl - pl, 8) and near(pt - ct, 8) and near(cw, L.POP_CAST) and near(ch2, L.POP_CAST)
                and near(fl - pl, L.POP_TEXT_X) and fl >= cl + cw + 8 and ft <= pt - 8 and rt - rh >= pt - L.POP_HEAD and ct - ch2 >= pt - L.POP_HEAD
                and near(r1l - pl, 8) and near(pl + pw - (r1l + r1w), 8) and r1t <= pt - L.POP_HEAD and r5t - r5h >= pt - ph + 4,
                "angler pop-out: a slim card: Cast at the left, the count and rate beside it, five rows under the head")
            check(near(pl + pw - (xl + xw), 6) and near(pt - xt, 6) and near(xw, L.POP_MINI) and near(xh, L.POP_MINI) and near(xl - (ml + mw), 3) and near(mt, xt) and near(mw, L.POP_MINI)
                and near(ml - (sl + sw), 3) and near(st, xt) and near(sw, L.POP_MINI) and fl + fw <= sl and #pop.controls == 3,
                "angler pop-out: three small controls in the corner: shop, maximize, shut")
            local e = pop.cast.edges
            check(pop.cast.icon:GetTexture() == "Interface\\Icons\\Trade_Fishing" and pop.cast.label:GetText() == "Cast" and pop.cast.label:GetParent() == pop.cast
                and pop.cast.label.__fontSize == 10 and pop.cast.shade == nil and #e == 4
                and e[1]:GetHeight() == L.POP_EDGE and e[2]:GetHeight() == L.POP_EDGE and e[3]:GetWidth() == L.POP_EDGE and e[4]:GetWidth() == L.POP_EDGE and L.POP_EDGE == 1
                and A.CAST_EDGE[1] < 1 and A.CAST_EDGE[2] < 0.82 and e[1].__vertex[1] == 0.6,
                "angler pop-out: Cast is a fishing icon with a small quiet Cast on it (no dark strip), in a thin muted frame")
            local dull = e[1].__vertex[3]
            GameTooltip:Hide()
            STUB.Script(pop.cast, "OnEnter")
            check(not GameTooltip.shown and e[1].__vertex[3] > dull and e[4].__vertex[2] == 1, "angler pop-out: under the mouse its frame warms up, with no tooltip (it says Cast on it)")
            STUB.Script(pop.cast, "OnLeave")
            check(e[1].__vertex[3] == dull and not GameTooltip.shown, "angler pop-out: (and settles again)")
            -- the click answers: the icon dips and flashes, and "+1" floats up off it
            local function shownFloats()
                local n, first = 0, nil
                for _, x in ipairs(pop.floats) do if x:IsShown() then n = n + 1 first = first or x end end
                return n, first
            end
            check(shownFloats() == 0 and pop.press == 0 and #pop.floats == L.POP_FLOATS, "angler pop-out: (nothing in the air before a cast)")
            check(pop.floats[1]:GetParent() == pop.floatLayer and pop.floatLayer:GetParent() == pop and pop.floatLayer:GetFrameLevel() > pop.cast:GetFrameLevel()
                and pop.floats[1].__fontSize == 15, "angler pop-out: the +1s are drawn on a layer over the Cast icon, a size bigger")
            STUB.Script(pop.cast, "OnClick")
            local n, fl1 = shownFloats()
            local _, y0 = STUB.rect(fl1)
            check(pop.press == 1 and n == 1 and fl1:GetText() == "+1" and fl1:GetAlpha() == 1, "angler pop-out: a cast presses the icon and floats a +1")
            STUB.Script(pop, "OnUpdate", L.POP_PRESS / 2)
            local il, it2, iw = STUB.rect(pop.cast.icon)
            local _, y1 = STUB.rect(fl1)
            check(near(pop.press, 0.5) and near(il - cl, 2.5) and near(ct - it2, 2.5) and near(pop.cast.flash:GetAlpha(), 0.225) and y1 > y0 and fl1:GetAlpha() < 1 and fl1:IsShown(),
                "angler pop-out: the icon dips and flashes, the +1 rises and fades")
            STUB.Script(pop, "OnUpdate", L.POP_PRESS)
            il, it2, iw = STUB.rect(pop.cast.icon)
            check(pop.press == 0 and near(il, cl) and near(it2, ct) and pop.cast.flash:GetAlpha() == 0 and fl1:IsShown(), "angler pop-out: the icon springs back")
            STUB.Script(pop, "OnUpdate", L.POP_FLOAT_LIFE)
            check(shownFloats() == 0, "angler pop-out: the +1 is gone in under a second")
            for _ = 1, L.POP_FLOATS + 3 do STUB.Script(pop.cast, "OnClick") end
            check(shownFloats() == L.POP_FLOATS and g.casts == L.POP_FLOATS + 4, "angler pop-out: fast clicking keeps six in the air, never more")
            STUB.Script(pop, "OnUpdate", L.POP_FLOAT_LIFE)
            -- the count runs up between the seconds
            g = fresh()
            g.fish, g.own, g.t = 100, { net = 10 }, ns.Now()
            A:Refresh()
            local rate = A:Rate()
            A.wait = 0.5
            STUB.Script(pop, "OnUpdate", 0)
            check(rate == 30 and pop.fish:GetText() == "100" and g.fish == 100, "angler pop-out: the count holds still between the once-a-second counts (running every frame, its last digits were a blur)")
            A.wait = 0
            STUB.Script(pop, "OnUpdate", 0)
            check(pop.fish:GetText() == "100" and pop.fish:GetText() == side.fish:GetText(), "angler pop-out: (the same number as the page)")
            -- the corner controls are faint until the mouse is over the card
            pop.reveal = 0
            STUB.Script(pop, "OnUpdate", 0.05)
            check(near(pop.close:GetAlpha(), 0.35) and near(pop.big:GetAlpha(), 0.35), "angler pop-out: the corner controls sit back")
            pop.IsMouseOver = function() return true end
            STUB.Script(pop, "OnUpdate", 0.075)
            local half = pop.close:GetAlpha()
            STUB.Script(pop, "OnUpdate", 0.2)
            check(half > 0.35 and half < 1 and pop.close:GetAlpha() == 1 and pop.shop:GetAlpha() == 1, "angler pop-out: and come up when the mouse is over it")
            pop.IsMouseOver = nil
            STUB.Script(pop, "OnUpdate", 0.5)
            check(near(pop.close:GetAlpha(), 0.35), "angler pop-out: (and sit back again)")
            g = fresh()
            A:Refresh()
        end
        -- the shop folds away, and the window with it (Jake: "collapse and open the store menu", "compact the menu when the shop is closed")
        do
            local L = A.layout
            STUB.Script(pop.shop, "OnEnter")
            check(pop.shop.tex:GetTexture() == A.SHOP_ART.open and pop.rule:IsShown() and near(pt - r1t, L.POP_LIST) and A:ShopOpen() and GameTooltip.lines[1] == "Hide the shop",
                "angler pop-out: the corner's shop button shows a minus while the shop is open")
            STUB.Script(pop.shop, "OnLeave")
            STUB.Script(pop.shop, "OnClick")
            local _, pt2, _, ph2 = STUB.rect(pop)
            check(not A:ShopOpen() and ns.db.games.anglerShopShut == true and pop.shop.tex:GetTexture() == A.SHOP_ART.shut and not pop.rows[1]:IsShown() and not pop.rows[5]:IsShown()
                and not pop.rule:IsShown() and near(ph2, A.PopHeight(false)) and ph2 < ph - 100 and near(ph2, L.POP_HEAD) and near(ph2, 64) and near(pt2, pt),
                "angler pop-out: shut, the rows go and the card shrinks to the count and Cast, its top where it was")
            STUB.Script(pop.shop, "OnEnter")
            check(GameTooltip.lines[1] == "Open the shop", "angler pop-out: (its button says so)")
            STUB.Script(pop.shop, "OnLeave")
            -- something you can afford behind the folded shop: its button glows gold
            STUB.Script(pop, "OnUpdate", 0.01)
            check(not pop.canBuy and pop.shop.tex.__vertex[2] == 1, "angler pop-out: (no glow with nothing to buy)")
            g.fish = 20
            A:Refresh()
            STUB.Script(pop, "OnUpdate", 0.01)
            check(pop.canBuy and pop.shop.tex.__vertex[2] == 0.82 and pop.shop:GetAlpha() >= 0.6, "angler pop-out: the shop button glows when you can afford something in it")
            g.fish = 0
            A:Refresh()
            STUB.Script(pop, "OnUpdate", 0.01)
            check(not pop.canBuy and pop.shop.tex.__vertex[2] == 1, "angler pop-out: (and stops when you can't)")
            STUB.Script(pop.cast, "OnClick")
            check(g.casts == 1 and pop.fish:GetText() == "1" and not pop.rows[1]:IsShown(), "angler pop-out: (Cast still works with the shop shut)")
            g.fish, g.total, g.life, g.casts = 0, 0, 0, 0
            A:TogglePop()
            A:TogglePop()
            local _, _, _, ph3 = STUB.rect(pop)
            check(near(ph3, A.PopHeight(false)) and not pop.rows[1]:IsShown(), "angler pop-out: it stays shut when the pop-out is opened again")
            STUB.Script(pop.shop, "OnClick")
            local _, pt4, _, ph4 = STUB.rect(pop)
            check(A:ShopOpen() and ns.db.games.anglerShopShut == nil and pop.rows[1]:IsShown() and pop.rows[5]:IsShown() and near(ph4, ph) and near(pt4, pt)
                and pop.shop.tex:GetTexture() == A.SHOP_ART.open, "angler pop-out: and opens again")
            g.fish = 20
            A:Refresh()
            STUB.Script(pop, "OnUpdate", 0.01)
            check(pop.canBuy and pop.shop.tex.__vertex[2] == 1, "angler pop-out: (no glow while the shop is open: you can see it)")
            g.fish = 0
            A:Refresh()
        end
        -- cast
        STUB.sounds = {}
        STUB.Script(pop.cast, "OnClick")
        check(g.casts == 1 and g.fish == 1 and pop.fish:GetText() == "1" and STUB.sounds[1] == SOUNDKIT.IG_BACKPACK_COIN_SELECT, "angler pop-out: Cast catches a fish and the count follows")
        -- buy
        check(pop.rows[1].name:GetText() == "Fishing Rod" and pop.rows[1].buy.label:GetText() == "15" and not pop.rows[1].buy:IsEnabled()
            and pop.rows[2].name:GetText() == "Cast Net" and pop.rows[1].icon:GetTexture() == "Interface\\Icons\\" .. A.CREW[1][5],
            "angler pop-out: the list sells the crew, greyed until you can pay")
        STUB.Script(pop.rows[1].buy, "OnClick")
        check(A:Owned(1) == 0, "angler pop-out: (a greyed button buys nothing)")
        g.fish = 20
        A:Refresh()
        STUB.Script(pop.rows[1].buy, "OnClick")
        check(A:Owned(1) == 1 and g.fish == 5 and pop.rows[1].name:GetText() == "Fishing Rod" and pop.rows[1].count:GetText() == "1" and pop.rows[2].count:GetText() == ""
            and pop.rows[1].count:GetParent() == pop.rows[1] and pop.rows[1].buy.label:GetText() == "17" and pop.fish:GetText() == "5",
            "angler pop-out: buying takes one, and the row says how many you have")
        -- the count is a number on the icon, so a long name can't push it off the row (Jake: "deep sea rig is too long")
        do
            local il, it3, iw, ih = STUB.rect(pop.rows[1].icon)
            local nl2, _, nw = STUB.rect(pop.rows[1].name)
            local bl2 = STUB.rect(pop.rows[1].buy)
            local kept = g.own
            g.own = { rig = 123 }
            A:Refresh()
            check(pop.rows[5].name:GetText() == "Fishery" and pop.rows[5].count:GetText() == "", "angler pop-out: (rows without any show no number)")
            STUB.Script(pop, "OnMouseWheel", -1)
            check(pop.rows[5].name:GetText() == "Deep Sea Rig" and pop.rows[5].count:GetText() == "123" and nl2 + nw <= bl2 and nl2 >= il + iw + 6,
                "angler pop-out: a Deep Sea Rig's count shows whole, on its icon, and the name ends before the price")
            STUB.Script(pop, "OnMouseWheel", 1)
            g.own = kept
            A:Refresh()
        end
        STUB.Script(pop.rows[1], "OnEnter")
        check(GameTooltip.shown and GameTooltip.lines[1] == "Fishing Rod" and GameTooltip.lines[2]:find("fish/sec each", 1, true), "angler pop-out: hovering a row says what it does")
        STUB.Script(pop.rows[1], "OnLeave")
        -- scroll to the tackle
        -- Crew / Tackle / Perks over the shop (Jake: "add the tabs for crew, tackle, and perks")
        do
            local L = A.layout
            local t1l, t1t, t1w, t1h = STUB.rect(pop.tabs[1])
            local t2l = STUB.rect(pop.tabs[2])
            local t3l, _, t3w = STUB.rect(pop.tabs[3])
            local ppl, ppt, ppw = STUB.rect(pop)
            local rr1l, rr1t, rr1w = STUB.rect(pop.rows[1])
            local _, sst, _, ssh = STUB.rect(pop.shop)
            check(#pop.tabs == 3 and pop.tabs[1].label:GetText() == "Crew" and pop.tabs[2].label:GetText() == "Tackle" and pop.tabs[3].label:GetText() == "Perks"
                and pop.tabs[1].selected and not pop.tabs[2].selected and pop.tab == "crew", "angler pop-out: Crew, Tackle and Perks tabs, Crew first")
            local ql, qt, qw = STUB.rect(pop.qty)
            check(near(ql + qw, rr1l + rr1w) and near(ql - (t3l + t3w), L.POP_TAB_GAP) and near(qt, t1t) and near(qw, L.POP_QTY_W) and qw >= 30 and pop.qty:IsShown()
                and pop.qty.label:GetText() == "x1", "angler pop-out: an x1 button ends the tab row")
            -- buy ten, or all you can afford (Jake: "we might need to implement a buy 10 button")
            do
                local keep = { g.fish, g.own }
                g.fish, g.own = 1000, {}
                A:Refresh()
                STUB.Script(pop.qty, "OnClick")
                check(A.qty == 10 and pop.qty.label:GetText() == "x10" and pop.rows[1].buy.label:GetText() == A.Short(A:Cost(1, 10)) and A.qtyBtn.label:GetText() == "Buy 10",
                    "angler pop-out: x10 prices ten (and the page's Buy button follows)")
                STUB.Script(pop.rows[1].buy, "OnClick")
                check(A:Owned(1) == 10 and pop.rows[1].count:GetText() == "10", "angler pop-out: and a click buys ten")
                STUB.Script(pop.qty, "OnClick")
                local can = A:Affordable(1)
                check(A.qty == "max" and pop.qty.label:GetText() == "max" and can > 1 and pop.rows[1].buy.label:GetText() == A.Short(A:Cost(1, can)), "angler pop-out: max prices all you can afford")
                STUB.Script(pop.rows[1].buy, "OnClick")
                check(A:Owned(1) == 10 + can and A:Affordable(1) == 0 and pop.rows[1].buy.label:GetText() == A.Short(A:Cost(1, 1)) and not pop.rows[1].buy:IsEnabled(),
                    "angler pop-out: and buys them (then shows the price of the next one, greyed)")
                STUB.Script(pop.qty, "OnClick")
                check(A.qty == 1 and pop.qty.label:GetText() == "x1", "angler pop-out: and round to one again")
                g.fish, g.own = keep[1], keep[2]
                A:Refresh()
            end
            check(near(t1l, rr1l) and t3l + t3w < ql and near(t2l - (t1l + t1w), L.POP_TAB_GAP) and near(ppt - t1t, L.POP_TAB_Y) and t1t <= ppt - L.POP_HEAD - 4 and sst ~= nil and ssh ~= nil
                and t1t - t1h >= rr1t + 4 and near(t1w, L.POP_TAB_W), "angler pop-out: the tabs span the list, between the head and the rows")
            check(#A:PopItems() == #A.CREW and A:PopItems()[1].crew == 1 and #A:PopItems("perks") == #A.PERKS, "angler pop-out: the Crew tab lists the crew")
            -- perks
            STUB.Script(pop.tabs[3], "OnClick")
            check(not pop.qty:IsShown(), "angler pop-out: (the x1 button is for crew: it's away on the other tabs)")
            check(pop.tab == "perks" and pop.tabs[3].selected and not pop.tabs[1].selected and pop.rows[1].name:GetText() == "Head Start"
                and pop.rows[1].buy.label:GetText() == "2 pearls" and not pop.rows[1].buy:IsEnabled() and pop.rows[1].tag:GetText() == ""
                and pop.rows[1].icon:GetTexture() == "Interface\\Icons\\" .. A.PERKS[1][5], "angler pop-out: the Perks tab sells perks for pearls")
            STUB.Script(pop.rows[1].buy, "OnClick")
            check(not A:Perk("start"), "angler pop-out: (not without the pearls)")
            g.pearls, g.earned = 3, 3
            A:Refresh()
            STUB.Script(pop.rows[1], "OnEnter")
            check(GameTooltip.lines[1] == "Head Start" and GameTooltip.lines[2] == A.PERKS[1][3], "angler pop-out: (a perk says its line)")
            STUB.Script(pop.rows[1], "OnLeave")
            STUB.Script(pop.rows[1].buy, "OnClick")
            check(A:Perk("start") and g.pearls == 1 and not pop.rows[1].buy:IsShown() and pop.rows[1].tag:GetText() == "Owned" and pop.rows[2].buy:IsShown()
                and not pop.rows[2].buy:IsEnabled(), "angler pop-out: a perk bought says Owned")
            g.pearls, g.earned, g.perks = 0, 0, {}
            -- the shop shut: no tabs
            STUB.Script(pop.shop, "OnClick")
            check(not pop.tabs[1]:IsShown() and not pop.tabs[3]:IsShown(), "angler pop-out: the tabs fold away with the shop")
            STUB.Script(pop.shop, "OnClick")
            check(pop.tabs[1]:IsShown() and pop.tab == "perks", "angler pop-out: (and come back on the tab you left)")
            -- tackle
            STUB.Script(pop.tabs[2], "OnClick")
            check(pop.tab == "tackle" and pop.offset == 0 and pop.rows[1].name:GetText() == "Sharp Hooks" and pop.rows[1].buy:IsShown() and pop.rows[1].tag:GetText() == ""
                and not pop.empty:IsShown(), "angler pop-out: the Tackle tab lists the tackle left to buy")
        end
        local items = A:PopItems()
        check(#items == #A.TACKLE and items[1].tackle[1] == "hooks" and items[2].tackle[1] == "rod2" and items[3].tackle[1] == "net2" and items[4].tackle[1] == "barbs"
            and items[#items].tackle[1] == "rift3", "angler pop-out: cheapest first")
        for _ = 1, 60 do STUB.Script(pop, "OnMouseWheel", -1) end
        check(pop.offset == #items - 5 and pop.rows[5].name:GetText() == "Master Abyssal Rift" and pop.rows[5].buy.label:GetText() == "36.00Qi", "angler pop-out: the wheel scrolls it, and stops at the end")
        g.fish = 1e20
        A:Refresh()
        STUB.Script(pop.rows[5].buy, "OnClick")
        check(A:Has("rift3") and #A:PopItems() == #items - 1 and pop.rows[5].name:GetText() ~= "Master Abyssal Rift" and pop.rows[5]:IsShown(),
            "angler pop-out: tackle bought leaves the list")
        STUB.Script(pop.rows[5], "OnEnter")
        check(GameTooltip.lines[1] == pop.rows[5].it.tackle[2] and GameTooltip.lines[2] == pop.rows[5].it.tackle[3], "angler pop-out: (tackle says its line)")
        STUB.Script(pop.rows[5], "OnLeave")
        for _ = 1, 60 do STUB.Script(pop, "OnMouseWheel", 1) end
        check(pop.offset == 0, "angler pop-out: (and back to the top)")
        local kept = g.tackle
        g.tackle = {}
        for _, tk in ipairs(A.TACKLE) do g.tackle[tk[1]] = true end
        A:Refresh()
        check(not pop.rows[1]:IsShown() and pop.empty:IsShown() and pop.empty:GetText() == "All the tackle is aboard.", "angler pop-out: with all the tackle bought the tab says so")
        g.tackle = kept
        STUB.Script(pop.tabs[1], "OnClick")
        check(pop.tab == "crew" and not pop.empty:IsShown() and pop.rows[1].name:GetText():find("Fishing Rod", 1, true), "angler pop-out: (back to the crew)")
        -- a school
        A.school = { kind = "haul", till = ns.Now() + 10 }
        A:Refresh()
        local scl, sct, scw, sch = STUB.rect(pop.school)
        local kl, kt, kw, kh = STUB.rect(pop.cast)
        local wl, _, ww = STUB.rect(pop)
        STUB.Script(pop, "OnUpdate", 0.01)
        check(pop.school:GetAlpha() >= 0.7 and pop.school:GetAlpha() <= 1, "angler pop-out: (a school breathes)")
        check(pop.school:IsShown() and side.school:IsShown() and not pop.buff:IsShown() and not pop.rate:IsShown() and pop.school.label:GetText() == "School! Grab it"
            and near(scl, kl + kw + 10) and near(scl + scw, wl + ww - 8) and near(sct - sch, kt - kh), "angler pop-out: a school shows on it too, beside Cast where the rate was")
        local before = g.fish
        STUB.Script(pop.school, "OnClick")
        check(A.school == nil and g.fish > before and not pop.school:IsShown() and pop.rate:IsShown() and g.schools == 1, "angler pop-out: and can be caught from it")
        A.buff = { kind = "frenzy", till = ns.Now() + 30 }
        A:Refresh()
        check(pop.buff:IsShown() and pop.buff:GetText() == "Feeding frenzy: 30s" and pop.rate:GetText() == side.rate:GetText(), "angler pop-out: a frenzy shows its time left")
        A.buff = nil
        -- it keeps the time itself with the main window off the page
        A.wait = 0
        STUB.Script(pop, "OnUpdate", 0.5)
        check(A.wait == 0, "angler pop-out: (with the page up, the page keeps the time)")
        ns.Editor:ShowTab("home")
        check(not crew:IsVisible() and pop:IsShown(), "angler pop-out: it stays up when the page is left")
        g.fish, g.t = 1000, ns.Now() - 10 -- (a sane number: next to the 1e20 above a few fish more wouldn't show)
        before = g.fish
        STUB.Script(pop, "OnUpdate", 0.5)
        check(g.fish == before, "angler pop-out: (not every frame)")
        STUB.Script(pop, "OnUpdate", 0.6)
        check(g.fish > before and pop.fish:GetText() == A.Short(g.fish), "angler pop-out: and counts the catch on once a second by itself")
        -- a school arriving chimes
        A.school, A.schoolAt = nil, ns.Now() - 1
        STUB.sounds = {}
        STUB.Script(pop, "OnUpdate", 1.1)
        check(A.school ~= nil and pop.school:IsShown() and STUB.sounds[1] == SOUNDKIT.TELL_MESSAGE, "angler pop-out: a school arriving shows and chimes")
        STUB.sounds = {}
        STUB.Script(pop, "OnUpdate", 1.1)
        check(STUB.sounds[1] == nil, "angler pop-out: (once)")
        A.school = nil
        -- maximize: the big page, the pop-out put away
        do
            local xl, xt, xw = STUB.rect(pop.close)
            local ml, mt, mw = STUB.rect(pop.big)
            check(near(ml + mw, xl - 3) and near(mt, xt) and near(mw, xw) and pop.big.tex ~= nil, "angler pop-out: a maximize button sits just left of the X")
            STUB.Script(pop.big, "OnEnter")
            check(GameTooltip.shown and GameTooltip.lines[1] == "Open the full Angler page", "angler pop-out: (it says what it does)")
            STUB.Script(pop.big, "OnLeave")
            check(not crew:IsVisible() and pop:IsShown(), "angler pop-out: (the page is away, the pop-out up)")
            STUB.Script(pop.big, "OnClick")
            check(crew:IsVisible() and Games.mode == "angler" and ns.Editor.currentTab == "games" and not pop:IsShown(), "angler pop-out: maximize opens Angler's page and puts the pop-out away")
            A:TogglePop()
            Games:SetMode("wowdle")
            STUB.Script(pop.big, "OnClick")
            check(ns.Editor.frame:IsShown() and Games.mode == "angler" and crew:IsVisible() and not pop:IsShown(), "angler pop-out: (from another game too, without shutting the window)")
            ns.Editor.frame:Hide()
            A:TogglePop()
            STUB.Script(pop.big, "OnClick")
            check(ns.Editor.frame:IsShown() and crew:IsVisible(), "angler pop-out: (and with the window shut)")
            ns.Editor:ShowTab("home")
            A:TogglePop()
        end
        -- shut, open
        STUB.Script(pop.close, "OnClick")
        check(not pop:IsShown(), "angler pop-out: the X shuts it")
        A:Refresh()
        check(A:TogglePop() == true and pop:IsShown() and A.pop == pop and A:TogglePop() == false and not pop:IsShown(), "angler pop-out: it opens and shuts, the same window each time")
        ns.Editor:ShowTab("games")
        Games:SetMode("angler")
        STUB.Script(side.pop, "OnClick")
        check(pop:IsShown(), "angler pop-out: Pop out on the page opens it")
        STUB.Script(side.pop, "OnClick")
        check(not pop:IsShown(), "angler pop-out: (and shuts it)")
        local _, st = STUB.rect(side)
        local sl, _, sw = STUB.rect(side)
        local bl, bt, bw, bh = STUB.rect(side.pop)
        local rl = STUB.rect(side.rank)
        local tl, _, tw = STUB.rect(side.title)
        check(near(sl + sw - (bl + bw), 12) and rl >= tl + tw and bt <= st and bt - bh >= st - A.layout.HEAD_H, "angler pop-out: its button sits at the right of the card's head, the rank beside the title")
    end

    -- updated and reloaded without a restart: no Angler yet, and nothing breaks
    local real = ns.Angler
    ns.Angler = nil
    STUB.printed = {}
    SlashCmdList.POGRAID("fish")
    check(#STUB.printed == 1 and STUB.printed[1]:find("/pog opens the window", 1, true), "angler: (nor does /pog fish)")
    STUB.printed = {}
    Games:SetMode("angler")
    SlashCmdList.POGRAID("angler")
    check(#STUB.printed == 1 and STUB.printed[1]:find("/pog opens the window", 1, true), "angler: before the restart its command is just unknown, and its tab does nothing")
    ns.Angler = real
    fresh()
    ns.db.games.angler = nil
    Games:SetMode("wowdle")
    ns.Editor:ShowTab("home")
end

-- 0.21.0: officers share the loot log (Jake: "i want the officer workflow to be very streamlined for us and
-- very accurate from a raid attendance, loot collected perspective") -----------------------------------------
;(function()
    local Loot, Att, Sync = ns.Loot, ns.Attendance, ns.Sync
    local G = ns.db.guild
    local def = Sync.collections.loot
    local store = Sync:Store("loot")
    local keepLoot, keepStore, keepSessions, keepActive = G.loot, {}, G.sessions, G.activeSession
    for id, rec in pairs(store) do keepStore[id] = rec end
    for id in pairs(store) do store[id] = nil end
    G.loot, G.sessions, G.activeSession = {}, {}, nil
    Att.sessionsCache, Loot.counts, Sync.index = nil, nil, nil
    local me, mate = Sync:Me(), "Otto Officer"
    local realOfficer, realAm = Sync.IsOfficer, Sync.AmOfficer
    Sync.IsOfficer = function(_, who) return who == mate or who == me end
    Sync.AmOfficer = function() return true end
    G.players["Lootie One"] = { inGuild = true, class = "MAGE" }
    G.players["Lootie Two"] = { inGuild = true, class = "ROGUE" }
    local now = ns.Now()
    local helm, cloak = STUB.Link(16900, "Stormrage Cover"), STUB.Link(17102, "Cloak of the Shrouded Mists")
    local function count()
        local n = 0
        for _ in pairs(G.loot) do n = n + 1 end
        return n
    end
    local function from(fields)
        local rec = { by = mate, author = mate, rev = fields.t }
        for k, v in pairs(fields) do rec[k] = v end
        -- as it travels: written out and read back
        local d, back = Sync:DecodeRecord(Sync:EncodeRecord(def, rec))
        return d == def and Sync:Apply(def, back)
    end

    check(def and def.code == "z" and Sync.byCode.z == def, "loot share: the log is a shared list of its own")

    -- another officer's entry arrives
    check(from({ id = "Otto-1", t = now - 500, player = "Lootie One", item = 16900, q = 4, boss = "Ragnaros", night = "N1", tag = "ms" }),
        "loot share: an officer's entry is taken")
    local e = Loot:Entries()[1]
    check(#Loot:Entries() == 1 and e.id == "Otto-1" and e.player == "Lootie One" and e.itemID == 16900 and e.boss == "Ragnaros"
        and e.tag == "ms" and e.quality == 4 and e.sessionId == "N1" and e.t == now - 500 and e.rec == mate
        and Loot.ItemID(e.link) == 16900, "loot share: with who, what, which boss, the night and the tag; the link made from the item's number")

    -- what other addons refuse
    Sync.IsOfficer = function() return false end
    check(not from({ id = "Otto-2", t = now, player = "Lootie One", item = 16901 }) and G.loot["Otto-2"] == nil,
        "loot share: only an officer adds to the log")
    check(not from({ id = "Otto-1", t = now - 500, rev = now, player = "Lootie Two", item = 16900 }) and G.loot["Otto-1"].player == "Lootie One",
        "loot share: (or changes it)")
    check(not from({ id = "Otto-1", t = now - 500, rev = now, deleted = true }) and #Loot:Entries() == 1, "loot share: (or deletes from it)")
    Sync.IsOfficer = function(_, who) return who == mate or who == me end
    check(not from({ id = "Otto-3", t = now, player = "Lootie One", item = 0 })
        and not from({ id = "Otto-3", t = now, player = "Lootie One", item = 16900.5 })
        and not from({ id = "Otto-3", t = now, item = 16900 })
        and not from({ id = "Otto-3", t = now, player = "Lootie One", item = 16900, tag = "mine" })
        and not from({ id = "Otto-3", t = now, player = ("x"):rep(61), item = 16900 })
        and not from({ id = ("i"):rep(81), t = now, player = "Lootie One", item = 16900 })
        and G.loot["Otto-3"] == nil, "loot share: an entry needs a player, a real item and a tag we know")

    -- what we log goes out
    local mine = Loot:AddManual("Lootie Two", cloak)
    local rec = store[mine.id]
    check(rec and rec.player == "Lootie Two" and rec.item == 17102 and rec.author == me and rec.by == me and rec.t == mine.t
        and mine.rev == rec.rev and mine.shared, "loot share: an entry of ours is shared as it's made")
    Loot:SetTag(mine, "os")
    check(store[mine.id].tag == "os" and store[mine.id].rev > rec.rev - 1 and store[mine.id] ~= nil, "loot share: a new tag is shared")
    local n = count()
    Loot:FromRecord(store[mine.id])
    check(count() == n and G.loot[mine.id] == mine, "loot share: (our own change coming back changes nothing)")

    -- two officers saw the same drop: one entry, on both
    check(from({ id = "Otto-4", t = mine.t - 40, player = "Lootie Two", item = 17102, tag = "ms" }), "loot share: (the other officer's copy of our drop)")
    check(count() == 3 and #Loot:Entries() == 2, "loot share: the same drop logged by two officers shows once")
    local shown
    for _, x in ipairs(Loot:Entries()) do if x.itemID == 17102 then shown = x end end
    check(shown == mine and shown.tag == "os", "loot share: the copy changed last is the one that counts")
    check(from({ id = "Otto-4", t = mine.t - 40, rev = mine.rev + 50, ed = mine.ed + 50, player = "Lootie Two", item = 17102, tag = "de" }), "loot share: (they tag theirs later)")
    check(G.loot["Otto-4"].ed == mine.ed + 50 and store[mine.id].ed == mine.ed, "loot share: (when an officer changed an entry travels with it)")
    for _, x in ipairs(Loot:Entries()) do if x.itemID == 17102 then shown = x end end
    check(#Loot:Entries() == 2 and shown.id == "Otto-4" and shown.tag == "de", "loot share: (theirs, once they change it after us)")
    -- deleting the drop doesn't bring the other copy back up
    STUB.Advance(100)
    Loot:Delete(shown)
    check(#Loot:Entries() == 1 and store["Otto-4"].deleted and store["Otto-4"].by == me and not G.loot[mine.id].deleted,
        "loot share: deleting a drop deletes it, whoever's copy is left")
    check(Loot:Entries()[1].id == "Otto-1", "loot share: (the other drops stay)")

    -- given to someone else: a copy that names the first owner still belongs with it
    local t2 = ns.Now()
    local ours = Loot:AddManual("Lootie One", STUB.Link(16901, "Stormrage Legguards"))
    Loot:Reassign(ours, "Lootie Two")
    check(ours.player == "Lootie Two" and ours.was == "Lootie One" and store[ours.id].was == "Lootie One" and store[ours.id].player == "Lootie Two",
        "loot share: giving an item to someone else is shared, with who it first went to")
    check(from({ id = "Otto-5", t = t2 - 20, player = "Lootie One", item = 16901 }), "loot share: (the other officer's copy, still naming the first owner)")
    local legs = {}
    for _, x in ipairs(Loot:Entries()) do if x.itemID == 16901 then legs[#legs + 1] = x end end
    check(#legs == 1 and legs[1] == ours and legs[1].player == "Lootie Two", "loot share: and their untouched copy doesn't hand it back")
    Loot:Reassign(ours, "Lootie Two")
    check(ours.was == "Lootie One", "loot share: (given to the same player again: nothing changes)")

    -- the same item for the same player later on is another drop
    check(from({ id = "Otto-6", t = t2 + 20 + Loot.DEDUPE_SECONDS + 1, player = "Lootie One", item = 16901 }), "loot share: (a second one, minutes later)")
    legs = {}
    for _, x in ipairs(Loot:Entries()) do if x.itemID == 16901 then legs[#legs + 1] = x end end
    check(#legs == 2, "loot share: the same item for the same player minutes apart is two drops")
    -- of copies nobody changed, the one updated last (the boss filled in) is the one shown
    local t9 = now - 5000
    check(from({ id = "Otto-9a", t = t9, player = "Lootie One", item = 16950 })
        and from({ id = "Otto-9b", t = t9 + 10, rev = t9 + 30, player = "Lootie One", item = 16950, boss = "Golemagg" })
        and from({ id = "Otto-9c", t = t9 + 20, player = "Lootie One", item = 16950 }), "loot share: (three untouched copies of one drop)")
    local nines = {}
    for _, x in ipairs(Loot:Entries()) do if x.itemID == 16950 then nines[#nines + 1] = x end end
    check(#nines == 1 and nines[1].id == "Otto-9b" and nines[1].boss == "Golemagg", "loot share: of untouched copies, the one updated last is shown")

    -- we don't write down a drop another officer's copy already covers
    STUB.instance = { "Skyreach Spire", "raid" }
    local wasLeader = STUB.isLeader
    STUB.isLeader = true
    local s = Att:Start()
    local t3 = ns.Now()
    check(from({ id = "Otto-7", t = t3, player = "Lootie One", item = 16902, boss = "Garr", night = "elsewhere" }), "loot share: (their entry reaches us first)")
    n = count()
    check(Loot:Record("Lootie One", STUB.Link(16902, "Stormrage Pauldrons"), "chat") == nil and count() == n,
        "loot share: a drop another officer already logged isn't logged again")
    local fresh = Loot:Record("Lootie Two", STUB.Link(16903, "Stormrage Belt"), "chat")
    check(fresh and store[fresh.id] and store[fresh.id].night == s.id and store[fresh.id].item == 16903, "loot share: one nobody has is, and is shared")
    -- deleted, then reported again by the game a moment later: it stays deleted
    Loot:Delete(fresh)
    n = count()
    check(Loot:Record("Lootie Two", STUB.Link(16903, "Stormrage Belt"), "history") == nil and count() == n, "loot share: a deleted drop reported again stays deleted")

    -- the other officer's night isn't the one we show: their loot still counts for ours
    Att:End(s)
    Att.sessionsCache, Loot.counts = nil, nil
    local theirs = G.loot["Otto-7"]
    check(theirs.sessionId == "elsewhere" and Loot:NightOf(theirs) == s.id, "loot share: loot from the other officer's recording belongs to the night we show")
    Loot.night = s.id
    local onNight = false
    for _, x in ipairs(Loot:Filtered()) do if x == theirs then onNight = true end end
    Loot.night = nil
    check(onNight and Loot:Counts()["Lootie One"].total >= 1, "loot share: (it's listed under that night and counted)")
    check(Loot:NightOf({ t = now - 9 * 86400, sessionId = "gone" }) == "gone", "loot share: (loot from no night we know keeps its own)")

    -- what was never shared goes out once
    G.loot["Local-1"] = { id = "Local-1", t = ns.Now(), player = "Lootie One", itemID = 16904, link = STUB.Link(16904, "Stormrage Bracers"), tag = "ms", rev = ns.Now() }
    Sync.AmOfficer = function() return false end
    check(Loot:ShareMissed() == 0 and store["Local-1"] == nil, "loot share: someone who isn't an officer shares nothing")
    Loot:SetTag(G.loot["Local-1"], "os")
    check(store["Local-1"] == nil and G.loot["Local-1"].tag == "os", "loot share: (their log still works, on their computer)")
    Sync.AmOfficer = function() return true end
    check(Loot:ShareMissed() == 1 and store["Local-1"] and store["Local-1"].tag == "os" and Loot:ShareMissed() == 0,
        "loot share: an officer's unshared entries go out, once")

    -- an item this computer hasn't seen: its name is filled in when the list is next drawn
    local realLink = ns.Gear.Link
    ns.Gear.Link = function(id) return ns.Wishlist.MakeLink(id, "Loading...", nil) end
    check(from({ id = "Otto-8", t = ns.Now(), player = "Lootie Two", item = 16905 }) and G.loot["Otto-8"].link:find("[Loading...]", 1, true),
        "loot share: (an item we've never seen arrives without its name)")
    ns.Gear.Link = function(id) return STUB.Link(id, "Stormrage Boots") end
    SlashCmdList.POGRAID("loot")
    Loot.night, Loot.player, Loot.search = nil, nil, nil
    Loot:Refresh()
    ns.Gear.Link = realLink
    check(not G.loot["Otto-8"].link:find("[Loading...]", 1, true) and Loot.ItemID(G.loot["Otto-8"].link) == 16905, "loot share: and gets it once the game knows it")

    -- a year on, the shared copy goes too
    local old = { id = "Otto-old", by = mate, author = mate, t = ns.Now() - Att.KEEP - 10, rev = ns.Now() - Att.KEEP - 10, player = "Lootie One", item = 16900 }
    check(not Sync:Apply(def, old), "loot share: an entry more than a year old isn't taken")

    G.players["Lootie One"], G.players["Lootie Two"] = nil, nil
    for id in pairs(store) do store[id] = nil end
    for id, r in pairs(keepStore) do store[id] = r end
    G.loot, G.sessions, G.activeSession = keepLoot, keepSessions, keepActive
    Att.sessionsCache, Loot.counts, Loot.shown, Sync.index = nil, nil, nil, nil
    Sync.IsOfficer, Sync.AmOfficer = realOfficer, realAm
    STUB.isLeader = wasLeader
    STUB.instance = { "Stormwind", "none" }
    ns.Editor:ShowTab("home")
end)()

-- 0.21.0: the loot council (Jake: "last few items received and on what date, maybe a quick and easy way to see
-- who hasnt received an item in a while") ---------------------------------------------------------------------
;(function()
    local Council, Loot, Att, Sync = ns.Council, ns.Loot, ns.Attendance, ns.Sync
    local G = ns.db.guild
    local store, wish, gear = Sync:Store("loot"), Sync:Store("wish"), Sync:Store("gear")
    local keepLoot, keepStore, keepSessions, keepActive, keepRoster = G.loot, {}, G.sessions, G.activeSession, STUB.roster
    for id, rec in pairs(store) do keepStore[id] = rec end
    for id in pairs(store) do store[id] = nil end
    G.loot, G.sessions, G.activeSession = {}, {}, nil
    local function fresh() Att.sessionsCache, Att.cache, Loot.counts, Loot.shown = nil, nil, nil, nil end
    fresh()
    local realAm, realOfficer = Sync.AmOfficer, Sync.IsOfficer
    Sync.AmOfficer = function() return true end
    Sync.IsOfficer = function() return true end
    local A, B, C = "Lootie One", "Lootie Two", "Lootie Three"
    G.players[A] = { inGuild = true, class = "DRUID", rank = "Raider" }
    G.players[B] = { inGuild = true, class = "ROGUE", rank = "Raider" }
    G.players[C] = { inGuild = true, class = "MAGE", rank = "Trial" }
    local now = ns.Now()
    local DAY = 86400
    local function night(id, ago, who)
        local s = { id = id, name = "Molten Core", start = now - ago, stop = now - ago + 3 * 3600, lastSnap = now - ago + 3 * 3600,
            snaps = 1, present = {}, benchSnaps = {}, overrides = {}, bosses = {} }
        for _, n in ipairs(who) do s.present[n] = 1 end
        G.sessions[id] = s
        return s
    end
    local n1 = night("N1", 15 * DAY, { A })
    local n2 = night("N2", 8 * DAY, { A, B })
    local n3 = night("N3", 1 * DAY, { A, B, C })
    local function drop(id, s, who, item, name, tag, after)
        G.loot[id] = { id = id, t = s.start + (after or 600), player = who, itemID = item, link = STUB.Link(item, name), quality = 4,
            sessionId = s.id, tag = tag, rev = s.start + (after or 600) }
    end
    drop("L1", n1, A, 16900, "Stormrage Cover", "ms")
    drop("L2", n3, B, 16901, "Bloodfang Hood", "ms")
    drop("L3", n3, B, 16902, "Offspec Staff", "os", 900)
    drop("L4", n2, A, 16903, "Banked Ring", "bank")
    fresh()
    STUB.roster = nil

    -- who is due: the most raids since a main spec item
    Council.scope, Council.item, Council.sel, Council.note = nil, nil, nil, nil
    check(Council:Scope() == "all", "council: outside a raid, everyone who has raided is listed")
    local rows = Council:Rows()
    local order = {}
    for i, r in ipairs(rows) do order[i] = r.name .. "=" .. r.since end
    check(table.concat(order, ",") == A .. "=2," .. C .. "=1," .. B .. "=0",
        "council: most due first: the most raids attended since their last main spec item (" .. table.concat(order, ",") .. ")")
    check(rows[1].last == G.loot.L1 and #rows[1].items == 2 and rows[1].items[1] == G.loot.L4 and rows[1].ms == 1,
        "council: an item for the bank doesn't count as their last one; it's still in their loot, newest first")
    check(rows[2].last == nil and rows[2].since == 1 and #rows[2].items == 0, "council: someone who's never had one counts every raid they came to")
    check(rows[3].last == G.loot.L2 and rows[3].ms == 1 and #rows[3].items == 2, "council: off spec loot doesn't reset the count")
    check(rows[1].att8 > rows[3].att8 and rows[3].att8 > rows[2].att8 and rows[1].att4 > 0, "council: with their attendance")

    -- an item up for a decision: whoever has it on a wishlist first
    local cloak = STUB.Link(17102, "Cloak of the Shrouded Mists")
    wish[B] = { id = B, author = B, by = B, t = now, rev = now, ids = ns.Crafting.Pack({ 17102, 16900 }) }
    wish[C] = { id = C, author = C, by = C, t = now, rev = now, ids = ns.Crafting.Pack({ 18000 }) }
    check(Council:SetItem("look " .. cloak .. " here") and Council.item.id == 17102 and Council.item.link == cloak, "council: an item is picked by its link")
    rows = Council:Rows()
    check(rows[1].name == B and rows[1].wants == true and rows[2].name == A and rows[2].wants == nil and rows[3].name == C and rows[3].wants == false,
        "council: whoever has the item on their wishlist comes first; no shared wishlist is not a no")
    check(Council:SetItem("no link") == nil and Council.item == nil, "council: (text that isn't an item clears it)")

    -- the page
    SlashCmdList.POGRAID("council")
    check(Council.page and Council.page:IsVisible() and Council.body:IsShown() and not Council.locked:IsShown(), "council: /pog council opens it, for an officer")
    local page, tbl, side = Council.page, Council.table, Council.side
    local pl, pt, pw = STUB.rect(page)
    local tl, tt, tw, th = STUB.rect(tbl)
    local sl, st, sw, sh = STUB.rect(side)
    local bl, bt, bw, bh = STUB.rect(Council.box)
    local kl, kt, kw = STUB.rect(Council.scopeBtn)
    check(tl - pl == 12 and (pl + pw) - (sl + sw) == 12 and sl - (tl + tw) == 12 and tt == st and th == sh and pt - (tt - th) - 608 == -12
        and sw == 264 and tw == 602,
        "council: the list and the picked player's card keep the page margins, one gap apart, same top and bottom")
    check(bl == tl and bt - pt == -30 and kl == sl and kw == sw and kt == bt, "council: the item box heads the list, Show heads the card")
    local r1 = Council.rows[1]
    check(r1.cells.player:GetText() == "Lootie One" and r1.cells.item:GetText() == G.loot.L1.link and r1.cells.date:GetText() == date("%m/%d", G.loot.L1.t)
        and r1.cells.since:GetText() == "2" and r1.cells.ms:GetText() == "1" and r1.cells.wish:GetText() == "" and r1.sel:IsShown(),
        "council: a row says who, their last main spec item and its date, raids since, and items; the first is picked")
    check(Council.rows[2].cells.item:GetText() == "Nothing yet" and Council.rows[2].cells.date:GetText() == "" and not Council.rows[4]:IsShown()
        and not Council.empty:IsShown(), "council: someone with nothing says so")
    check(side:IsShown() and side.name:GetText() == "Lootie One" and side.sub:GetText() == "Raider" and side.facts[1].value:GetText():find(" / ", 1, true)
        and side.facts[3].label:GetText() == "Raids since the last one" and side.facts[3].value:GetText() == "2" and not side.facts[4].label:IsShown(),
        "council: the card has the picked raider's attendance and how long they've waited")
    check(side.loot[1].entry == G.loot.L4 and side.loot[1].tag:GetText() == "Bank" and side.loot[1].date:GetText() == date("%m/%d", G.loot.L4.t)
        and side.loot[2].entry == G.loot.L1 and side.loot[2].tag:GetText() == "MS" and not side.loot[3]:IsShown() and not side.none:IsShown(),
        "council: and their recent loot with dates and tags")
    check(not side.give:IsShown() and not side.other:IsShown() and not Council.clearBtn:IsShown()
        and Council.box.hint:GetText() == "Shift-click an item here", "council: nothing to give until an item is picked")
    STUB.Script(Council.rows[2], "OnClick")
    check(Council.sel == C and Council.rows[2].sel:IsShown() and not r1.sel:IsShown() and side.name:GetText() == "Lootie Three"
        and side.facts[3].label:GetText() == "Raids attended" and side.none:IsShown(), "council: clicking a row picks that raider")
    -- loot logged while the page is up shows on it
    local banked = Loot:AddManual(C, STUB.Link(16910, "Shard for the bank"), "bank")
    check(banked.tag == "bank" and side.loot[1].entry == banked and side.loot[1].tag:GetText() == "Bank" and not side.none:IsShown()
        and Council.rows[2].cells.item:GetText() == "Nothing yet", "council: loot logged while the page is open shows on it")
    G.loot[banked.id], store[banked.id] = nil, nil
    fresh()
    Council:Refresh()

    -- shift-clicking an item with the page up picks it
    local realInstant = C_Item.GetItemInfoInstant
    C_Item.GetItemInfoInstant = function(id) return id, "Armor", "Cloth", "INVTYPE_CLOAK" end
    gear[B] = { id = B, author = B, by = B, t = now, rev = now, race = 1, sex = 2, items = ns.Gear.Pack({ [15] = 18208, [1] = 16908 }) }
    ChatEdit_InsertLink(cloak)
    check(Council.item and Council.item.id == 17102 and Council.box.hint:GetText() == cloak and Council.clearBtn:IsShown(), "council: shift-clicking an item picks it")
    check(Council.rows[1].cells.player:GetText() == "Lootie Two" and Council.rows[1].cells.wish:GetText() == "Wants"
        and Council.status:GetText() == "On 1 wishlist here: first in the list.", "council: the list re-sorts around it")
    STUB.Script(Council.rows[1], "OnClick")
    check(side.facts[4].label:GetText() == "Wishlist" and side.facts[4].value:GetText() == "Wants it" and side.facts[5].label:GetText() == "Wearing"
        and Loot.ItemID(side.facts[5].value:GetText()) == 18208 and not side.facts[6].label:IsShown() and side.give:IsShown() and side.other:IsShown(),
        "council: with an item, the card says if they want it and what they wear in its place")
    STUB.Script(Council.rows[2], "OnClick")
    check(side.name:GetText() == "Lootie One" and side.facts[4].value:GetText() == "None shared" and side.facts[5].value:GetText() == "Not shared",
        "council: a raider without the addon still shows, with what the officers recorded")
    local gl, gt, gw, gh = STUB.rect(side.give)
    local ol, ot, ow = STUB.rect(side.other)
    check(gl - sl == 10 and (sl + sw) - (ol + ow) == 10 and ol - (gl + gw) == 8 and gt == ot and (gt - gh) - (st - sh) == 10,
        "council: the Give buttons span the card's foot inside its margin")

    -- giving it: in the log at once, tagged; the loot line that follows is the same item, once
    STUB.instance = { "Skyreach Spire", "raid" }
    local wasLeader = STUB.isLeader
    STUB.isLeader = true
    local s = Att:Start()
    s.rosterId = nil -- (or everyone on the test roster counts as a raider of this night)
    fresh()
    Council:Refresh()
    Council.sel = A
    local menu = Council:OtherMenu()
    check(#menu == 5 and menu[2].text == "Off spec" and menu[5].text == "Guild bank", "council: Other offers the tags besides main spec")
    local count = ns.Count(G.loot)
    menu[2].func()
    local given
    for _, e in pairs(G.loot) do if e.itemID == 17102 then given = e end end
    check(given and ns.Count(G.loot) == count + 1 and given.player == A and given.tag == "os" and given.aw and given.sessionId == s.id
        and store[given.id] and store[given.id].aw == true and store[given.id].tag == "os" and store[given.id].ed == given.ed,
        "council: giving an item writes it in the log at once, tagged, and shares it")
    check(Council.item == nil and Council.status:GetText():find("Given. ", 1, true) == 1 and Council.status:GetText():find("Lootie One, off spec", 1, true)
        and not side.give:IsShown(), "council: and the page goes back to who is due, saying what was given")
    STUB.Advance(300)
    check(Loot:Record(A, cloak, "chat") == nil and ns.Count(G.loot) == count + 1 and given.matched and given.tag == "os",
        "council: the master looter handing it over minutes later is that entry, not a second item")
    STUB.Advance(200)
    local again = Loot:Record(A, cloak, "chat")
    check(again and again ~= given and ns.Count(G.loot) == count + 2, "council: (a second one of the same after that is its own drop)")
    Loot:Delete(again)
    -- the other way round: handed over first, decided on the page after
    local belt = STUB.Link(16904, "Stormrage Belt")
    local first = Loot:Record(B, belt, "chat")
    STUB.Advance(240)
    Council:SetItem(belt)
    Council.sel = B
    count = ns.Count(G.loot)
    local e = Council:Award("de")
    check(first and e == first and first.tag == "de" and ns.Count(G.loot) == count and not first.aw, "council: an item already handed over just gets its tag")
    Council:SetItem(belt)
    Council.sel = B
    check(Council:Award("nonsense") == nil and Council.item ~= nil, "council: (only a tag we know)")
    check(Loot:Award(B, belt, "nonsense") == nil and Loot:Award(nil, belt, "ms") == nil and Loot:Award(B, "no link", "ms") == nil and first.tag == "de",
        "council: (the log takes an award only with a player, an item and a known tag)")
    -- another officer's untouched copy written a moment after a decision doesn't undo it
    local def = Sync.collections.loot
    check(Sync:Apply(def, { id = "Otto-c1", by = "Otto", author = "Otto", t = given.t + 5, rev = given.t + 5, player = A, item = 17102, tag = "ms" }),
        "council: (another officer's copy of the awarded drop arrives)")
    local shown
    for _, x in ipairs(Loot:Entries()) do if x.itemID == 17102 then shown = x end end
    check(shown == given and shown.tag == "os", "council: a decision counts over a copy nobody touched, even one written after it")

    -- in a raid: who's here
    Council:SetItem(nil)
    STUB.roster = { { name = A, class = "DRUID" }, { name = C, class = "MAGE" } }
    Council.scope = nil
    fresh()
    Council:Refresh()
    check(Council:Scope() == "raid" and #Council.data == 2 and Council.scopeBtn.label:GetText() == "In the raid", "council: in a raid, the raid is listed")
    Council:ScopeMenu()[3].func()
    check(Council:Scope() == "all" and #Council.data == 3 and Council.scopeBtn.label:GetText() == "All raiders", "council: Show switches to all raiders")
    Council:ScopeMenu()[2].func()
    STUB.roster = nil
    Council:Refresh()
    check(#Council.data == 0 and Council.empty:IsShown() and Council.empty:GetText():find("not in a raid", 1, true) and not side:IsShown(),
        "council: asked for the raid outside one, it says so")
    Council.scope = nil

    -- officers only
    Council:SetItem(belt)
    Sync.AmOfficer = function() return false end
    Council:Refresh()
    count = ns.Count(G.loot)
    check(Council.locked:IsShown() and not Council.body:IsShown() and Council:Award("ms") == nil and ns.Count(G.loot) == count,
        "council: someone who isn't an officer sees that it's for officers, and can give nothing")
    Sync.AmOfficer = function() return true end

    C_Item.GetItemInfoInstant = realInstant
    Att:End(s)
    Council.scope, Council.item, Council.sel, Council.note, Council.data = nil, nil, nil, nil, nil
    G.players[A], G.players[B], G.players[C] = nil, nil, nil
    wish[B], wish[C], gear[B] = nil, nil, nil
    for id in pairs(store) do store[id] = nil end
    for id, r in pairs(keepStore) do store[id] = r end
    G.loot, G.sessions, G.activeSession = keepLoot, keepSessions, keepActive
    Sync.AmOfficer, Sync.IsOfficer = realAm, realOfficer
    Sync.index = nil
    fresh()
    STUB.roster, STUB.isLeader = keepRoster, wasLeader
    STUB.instance = { "Stormwind", "none" }
    ns.Editor:ShowTab("home")
end)()

-- 0.21.1: a trade moves the item in the log (Jake, after the first raid with plain master loot: "we just used the
-- default master loot stuff and traded the items to people who won the roll. doesnt look like the true recipients
-- were tracked") ----------------------------------------------------------------------------------------------
;(function()
    local Loot, Sync = ns.Loot, ns.Sync
    local G = ns.db.guild
    local keepLoot = G.loot
    G.loot = {}
    Loot.counts = nil
    local realAm = Sync.AmOfficer
    Sync.AmOfficer = function() return true end
    local me = ns.PlayerName()
    local sword, belt, ring = STUB.Link(17182, "Sulfuras"), STUB.Link(16864, "Belt of Might"), STUB.Link(17063, "Band of Accuria")
    local function shown(id)
        local out = {}
        for _, e in ipairs(Loot:Entries()) do if e.itemID == id then out[#out + 1] = e end end
        return out
    end
    local function trade(who, give, get, how)
        STUB.units.NPC = { first = who:match("^(%S+)"), last = who:match("^%S+ (.+)$") }
        STUB.trade = { give = {}, get = {} }
        STUB.Fire("TRADE_SHOW")
        STUB.trade = { give = give or {}, get = get or {} }
        STUB.Fire("TRADE_PLAYER_ITEM_CHANGED", 1)
        STUB.Fire("TRADE_ACCEPT_UPDATE", 0, 1)
        STUB.Fire("TRADE_ACCEPT_UPDATE", 1, 1)
        -- the window is empty again by the time the game says how it went
        STUB.trade = { give = {}, get = {} }
        STUB.Fire("TRADE_PLAYER_ITEM_CHANGED", 1)
        STUB.Fire("TRADE_ACCEPT_UPDATE", 0, 0)
        STUB.Fire("TRADE_CLOSED")
        STUB.trade = nil
        if how == "cancel" then STUB.Fire("UI_INFO_MESSAGE", 1, ERR_TRADE_CANCELLED)
        elseif how == "old" then STUB.Fire("UI_INFO_MESSAGE", ERR_TRADE_COMPLETE)
        else STUB.Fire("UI_INFO_MESSAGE", 1, ERR_TRADE_COMPLETE) end
    end

    -- we looted the boss as master looter, and hand the sword to the winner
    local held = Loot:AddManual(me, sword, "ms")
    local other = Loot:AddManual(me, belt, "ms")
    me = held.player
    STUB.printed = {}
    trade("Winnie Roll", { sword })
    check(held.player == "Winnie Roll" and held.was == me and held.ed and #shown(17182) == 1 and other.player == me
        and printedContains("is now down as Winnie Roll's"), "trade: an item the looter trades away goes to who got it")
    check(Loot.trade == nil, "trade: (and the trade is forgotten)")
    -- the same trade can't count twice, and something that isn't in the log is just a trade
    STUB.Fire("UI_INFO_MESSAGE", 1, ERR_TRADE_COMPLETE)
    trade("Someone Else", { ring })
    check(held.player == "Winnie Roll" and #shown(17063) == 0 and other.player == me, "trade: a trade of something that isn't in the log changes nothing")
    -- called off
    trade("Someone Else", { belt }, nil, "cancel")
    STUB.Fire("UI_INFO_MESSAGE", 1, ERR_TRADE_COMPLETE)
    check(other.player == me and other.was == nil, "trade: a trade that was called off changes nothing")
    STUB.units.NPC = { first = "Someone", last = "Else" }
    STUB.trade = { give = { belt }, get = {} }
    STUB.Fire("TRADE_SHOW")
    STUB.Fire("TRADE_ACCEPT_UPDATE", 1, 0)
    check(Loot.trade and Loot.trade.who == "Someone Else" and #Loot.trade.give == 1, "trade: (what's in the window is noted when a side accepts)")
    STUB.Fire("TRADE_REQUEST_CANCEL")
    STUB.Fire("UI_INFO_MESSAGE", 1, ERR_TRADE_COMPLETE)
    check(other.player == me, "trade: (nor one that was turned down)")
    -- the winner hands it back, and it goes to someone else (the game's message alone, as older clients send it)
    trade("Winnie Roll", nil, { sword }, "old")
    check(held.player == me and held.was == me, "trade: an item handed back to us is ours again")
    trade("Second Pick", { sword, belt })
    check(held.player == "Second Pick" and other.player == "Second Pick" and #shown(17182) == 1 and #shown(16864) == 1,
        "trade: every item in the trade changes owner")
    -- two of one item in the bags: the older one goes first, then the other
    G.loot = {}
    local a = Loot:AddManual(me, ring, "ms")
    local b = Loot:AddManual(me, ring, "ms")
    a.t, b.t = ns.Now() - 600, ns.Now() - 300
    trade("Winnie Roll", { ring })
    check(a.player == "Winnie Roll" and b.player == me, "trade: of two of the same item, the older one goes first")
    trade("Second Pick", { ring })
    check(b.player == "Second Pick" and a.player == "Winnie Roll", "trade: (then the other)")
    -- an item from another night is nobody's business
    G.loot = {}
    local ancient = Loot:AddManual(me, ring, "ms")
    ancient.t = ns.Now() - Loot.TRADE_WINDOW - 5
    trade("Winnie Roll", { ring })
    check(ancient.player == me, "trade: an item from long ago isn't touched")
    ancient.t = ns.Now() - Loot.TRADE_WINDOW + 5
    trade("Winnie Roll", { ring })
    check(ancient.player == "Winnie Roll", "trade: (hours later the same night is)")
    -- the council already gave it to them: the looter's own line goes, and theirs stays, once
    G.loot = {}
    local mine = Loot:AddManual(me, sword, "ms")
    mine.t = ns.Now() - 60
    local given = Loot:Award("Winnie Roll", sword, "os")
    check(given and given ~= mine and #shown(17182) == 2, "trade: (the council's award and the looter's line are two lines)")
    trade("Winnie Roll", { sword })
    local left = shown(17182)
    check(#left == 1 and left[1] == given and given.tag == "os" and mine.deleted and given.matched, "trade: an item the council already gave them isn't counted twice")
    -- only the other side has accepted so far when the game completes it: still noted
    G.loot = {}
    local late = Loot:AddManual(me, belt, "ms")
    STUB.units.NPC = { first = "Winnie", last = "Roll" }
    STUB.trade = { give = { belt }, get = {} }
    STUB.Fire("TRADE_SHOW")
    STUB.Fire("TRADE_ACCEPT_UPDATE", 0, 1)
    STUB.trade = nil
    STUB.Fire("UI_INFO_MESSAGE", 1, ERR_TRADE_COMPLETE)
    check(late.player == "Winnie Roll", "trade: the other side accepting first is enough to note the trade")
    -- a new trade starts clean: what the last one held (it never finished) isn't carried over
    local stale = Loot:AddManual(me, ring, "ms")
    Loot.trade = { who = "Winnie Roll", give = { ring }, get = {} }
    STUB.Fire("TRADE_SHOW")
    STUB.Fire("UI_INFO_MESSAGE", 1, ERR_TRADE_COMPLETE)
    check(stale.player == me and Loot.trade == nil, "trade: a new trade window forgets the last one")
    STUB.printed = {}
    check(Loot:Traded(me, me, ring) == nil and #STUB.printed == 0 and stale.was == nil, "trade: (nobody trades with themselves)")
    -- nothing to read: no window, or a name the game keeps to itself
    local realLink = GetTradePlayerItemLink
    GetTradePlayerItemLink = nil
    Loot.trade = nil
    Loot:TradeSnapshot()
    GetTradePlayerItemLink = realLink
    STUB.units.NPC = nil
    Loot:TradeSnapshot()
    check(Loot.trade == nil and Loot:Traded(me, me, sword) == nil and Loot:Traded(me, "Winnie Roll", "no link") == nil, "trade: nothing to go on is left alone")

    STUB.units.NPC, STUB.trade = nil, nil
    G.loot = keepLoot
    Loot.counts, Loot.trade = nil, nil
    Sync.AmOfficer = realAm
    local store = Sync:Store("loot")
    if store then for id, r in pairs(store) do if not keepLoot[id] then store[id] = nil end end end
    Sync.index = nil
end)()

-- 0.21.1: loot for pugs in the raid, items still with the looter, rosters from the website and the export for it
-- (Jake: "yes build all of it") -----------------------------------------------------------------------------
;(function()
    local Loot, Att, Roster, Sync, Export, UI = ns.Loot, ns.Attendance, ns.Roster, ns.Sync, ns.Export, ns.UI
    local G = ns.db.guild
    local keepLoot, keepSessions, keepActive, keepRosters, keepSelected = G.loot, G.sessions, G.activeSession, G.rosters, G.selected
    local keepRaid, keepInstance, keepLeader, keepMin = STUB.roster, STUB.instance, STUB.isLeader, G.lootMinQuality
    local realAm = Sync.AmOfficer
    Sync.AmOfficer = function() return true end
    G.loot, G.sessions, G.activeSession, G.rosters, G.selected = {}, {}, nil, {}, nil
    G.lootMinQuality = 3
    local function fresh() Att.sessionsCache, Att.cache, Loot.counts, Loot.shown = nil, nil, nil, nil end
    fresh()
    local me = ns.PlayerName()
    local R1, R2, R3, R4 = Att:Key("Raider01"), Att:Key("Raider02"), Att:Key("Raider03"), Att:Key("Raider04")
    check(G.players[R1] and G.players[R1].inGuild and G.players[R4] and G.players[R4].inGuild and not G.players["Puggo Stranger"],
        "site: (guild members and a stranger to work with)")

    -- a raid with a pug in it; Raider01 is the master looter
    STUB.instance = { "Skyreach Spire", "raid" }
    STUB.isLeader = true
    STUB.roster = { { name = "Raider01", class = "WARRIOR" }, { name = "Puggo Stranger", class = "MAGE" }, { name = me, class = "HUNTER" },
        { name = "Raider02", class = "PRIEST" } }
    STUB.loot = { "master", nil, 1 }
    local s = Att:Start()
    check(Loot.MasterLooter() == "Raider01" and Loot.InRaid("Puggo") and Loot.InRaid("Puggo Stranger") and not Loot.InRaid("Nobody")
        and not Loot.InRaid(nil), "pug loot: (who is in the raid, and who hands out the loot)")
    local wand, axe, robe, ring = STUB.Link(19861, "Touch of Chaos"), STUB.Link(17073, "Earthshaker"), STUB.Link(16815, "Robes of Prophecy"),
        STUB.Link(19138, "Band of Sulfuras")
    STUB.Fire("CHAT_MSG_LOOT", "Puggo receives loot: " .. wand .. ".")
    STUB.Fire("CHAT_MSG_LOOT", "Nobody receives loot: " .. wand .. ".")
    local es = Loot:Entries()
    check(#es == 1 and es[1].player == "Puggo Stranger" and es[1].itemID == 19861 and not es[1].held and not Loot:WithLooter(es[1]),
        "pug loot: an item given to someone in the raid from outside the guild is logged, and only them")
    STUB.roster = nil
    STUB.Fire("CHAT_MSG_LOOT", "Puggo receives loot: " .. ring .. ".")
    check(#Loot:Entries() == 1, "pug loot: (outside a raid, strangers' loot is still nobody's business)")
    STUB.roster = { { name = "Raider01", class = "WARRIOR" }, { name = "Puggo Stranger", class = "MAGE" }, { name = me, class = "HUNTER" },
        { name = "Raider02", class = "PRIEST" } }

    -- the master looter picks two things up: they're theirs in the log, and marked as not handed on
    STUB.Fire("CHAT_MSG_LOOT", "Raider01 receives loot: " .. axe .. ".")
    STUB.Fire("CHAT_MSG_LOOT", "Raider01 receives loot: " .. robe .. ".")
    STUB.Fire("CHAT_MSG_LOOT", "Raider02 receives loot: " .. ring .. ".")
    local byItem = {}
    for _, e in ipairs(Loot:Entries()) do byItem[e.itemID] = e end
    local eAxe, eRobe, eRing = byItem[17073], byItem[16815], byItem[19138]
    check(eAxe and eAxe.player == R1 and eAxe.held == true and Loot:WithLooter(eAxe) and Loot:WithLooter(eRobe) and eRing.held == nil
        and not Loot:WithLooter(eRing) and #Loot:Leftovers(s.id) == 2 and #Loot:Leftovers("another night") == 0 and #Loot:Leftovers() == 2,
        "held: what the master looter picks up is marked as still with them, and nobody else's is")
    ns.Editor:ShowTab("loot")
    Loot.night, Loot.player = nil, nil
    Loot:Refresh()
    local shownTag = {}
    for _, row in ipairs(Loot.rows) do
        if row.entry then shownTag[row.entry.itemID] = { row.cells.tag:GetText(), row.cells.tag.__textColor[1] } end
    end
    check(shownTag[17073] and shownTag[17073][1] == "Held" and shownTag[17073][2] == 1 and shownTag[19138][1] == "MS" and shownTag[19138][2] == 0.4 and shownTag[19861][1] == "MS",
        "held: the loot list shows Held where the tag would be")
    -- another officer's copy of the drop, which doesn't know: still the looter's
    local copy = { id = "zz-copy", t = eAxe.t + 1, rev = eAxe.rev + 50, player = R1, itemID = 17073, link = axe, quality = 4, tag = "ms", sessionId = s.id }
    G.loot[copy.id] = copy
    local best
    for _, e in ipairs(Loot:Entries()) do if e.itemID == 17073 then best = e end end
    check(best == copy and Loot:WithLooter(copy) and #Loot:Leftovers(s.id) == 2, "held: (another officer's copy of the same drop counts as held too)")
    copy.t = eAxe.t + Loot.DEDUPE_SECONDS + 5
    check(not Loot:WithLooter(copy), "held: (but not a different drop of the same item)")
    G.loot[copy.id] = nil
    -- handing it on, or settling it with a tag, clears the mark
    Loot:Traded(R1, "Puggo Stranger", axe)
    check(eAxe.player == "Puggo Stranger" and not Loot:WithLooter(eAxe) and #Loot:Leftovers(s.id) == 1, "held: an item traded on is no longer held")
    -- the night ends with one left: the officer is told
    STUB.printed = {}
    Att:End(s)
    check(printedContains("loot: 1 item is still down as Raider01's") and printedContains("Trade it on"), "held: ending the night says what the looter still has")
    Loot:SetTag(eRobe, "os")
    check(not Loot:WithLooter(eRobe) and #Loot:Leftovers() == 0, "held: an item an officer has tagged is settled")
    STUB.printed = {}
    check(Loot:Remind(s) == 0 and #STUB.printed == 0 and Loot:Remind(nil) == 0, "held: nothing left, nothing said")
    eRobe.ed = nil
    eRobe.deleted = true
    check(not Loot:WithLooter(eRobe) and not Loot:WithLooter(nil), "held: (nor a deleted one)")
    eRobe.deleted, eRobe.ed = nil, 5
    -- other loot methods, and how the game says who the looter is
    STUB.loot = { "group" }
    local viaGroup = Loot.MasterLooter()
    STUB.loot = { "master", 0 }
    local viaSelf = Loot.MasterLooter()
    STUB.loot = { "master", nil, 4 }
    local viaRaid = Loot.MasterLooter()
    local realMethod = GetLootMethod
    GetLootMethod = nil
    local none = Loot.MasterLooter()
    C_PartyInfo = C_PartyInfo or {}
    local realNew = C_PartyInfo.GetLootMethod
    C_PartyInfo.GetLootMethod = function() return 2, nil, 2 end
    local viaNew = Loot.MasterLooter()
    C_PartyInfo.GetLootMethod = function() return 1, nil, 2 end
    local viaNewGroup = Loot.MasterLooter()
    C_PartyInfo.GetLootMethod = function() error("no") end
    local broken = Loot.MasterLooter()
    C_PartyInfo.GetLootMethod = realNew
    GetLootMethod = realMethod
    check(viaGroup == nil and viaSelf == me and viaRaid == "Raider02" and none == nil and viaNew == "Puggo Stranger" and viaNewGroup == nil and broken == nil,
        "held: the master looter is read however the game tells it, and nobody when it doesn't")
    STUB.loot = nil

    -- the export for the website -----------------------------------------------------------------------
    s.name = "Sky~reach\nSpire"
    table.insert(s.bosses, { name = "High Sage: Viryx/2", success = true, t = s.start + 90 })
    fresh()
    local text = Export:Text()
    local lines = {}
    for line in (text .. "\n"):gmatch("(.-)\n") do lines[#lines + 1] = line end
    local function has(prefix)
        for _, l in ipairs(lines) do if l:sub(1, #prefix) == prefix then return l end end
    end
    check(lines[1] == Export.MARK .. table.concat({ ns.guildKey, ns.Now(), ns.VERSION, Export.DAYS }, "~") and lines[#lines] == "E~" .. (#lines - 1),
        "export: starts with its marker and ends with how many lines it has")
    check(has("N~" .. s.id .. "~" .. s.start .. "~" .. s.stop .. "~Sky reach Spire~High Sage  Viryx 2:1:90") ~= nil,
        "export: a night with its times, name and bosses, with nothing in the text that would break the format")
    check(has("A~" .. s.id .. "~Puggo Stranger~100~present") and has("A~" .. s.id .. "~" .. R1 .. "~100~present"), "export: who was there, with credit and status")
    local lAxe = has("L~" .. eAxe.id .. "~")
    check(lAxe == table.concat({ "L", eAxe.id, eAxe.t, "Puggo Stranger", 17073, "Earthshaker", 4, "", s.id, "ms", R1, 0 }, "~"),
        "export: an item with who has it, who first did, its tag and night")
    eRobe.ed = nil
    text = Export:Text()
    check(text:find("L~" .. eRobe.id .. "~" .. eRobe.t .. "~" .. R1 .. "~16815~Robes of Prophecy~4~~" .. s.id .. "~os~~1", 1, true),
        "export: (and whether it's still with the looter)")
    eRobe.ed = 5
    check(has("P~Puggo Stranger~MAGE~0~100~100~100") and has("P~" .. R1 .. "~" .. tostring(G.players[R1].class) .. "~1~100~100~100"),
        "export: each player once, with class, guild or not, and attendance")
    local nP, nN = 0, 0
    for _, l in ipairs(lines) do
        if l:sub(1, 2) == "P~" then nP = nP + 1 end
        if l:sub(1, 2) == "N~" then nN = nN + 1 end
    end
    check(nP == 4 and nN == 1, "export: (nobody twice)")
    -- only the last while: older nights and items stay home
    local oldStart, oldT = s.start, eRing.t
    s.start = ns.Now() - Export.DAYS * 86400 - 10
    eRing.t = ns.Now() - Export.DAYS * 86400 - 10
    fresh()
    local recent = Export:Text()
    check(not recent:find("\nN~", 1, true) and not recent:find("~19138~", 1, true) and recent:find("~17073~", 1, true)
        and Export:Text(Export.DAYS + 1):find("\nN~", 1, true), "export: covers the last " .. Export.DAYS .. " days unless asked for more")
    s.start, eRing.t = oldStart, oldT
    fresh()
    -- the copy box, from either page's Export menu
    local realCopy, copied = UI.CopyBox, nil
    UI.CopyBox = function(title, body) copied = { title, body } end
    Export:Copy()
    UI.CopyBox = realCopy
    check(copied and copied[1]:find("website", 1, true) and copied[2] == Export:Text(), "export: Copy for the website puts it in the copy box")
    local function menuHas(btn)
        local realMenu, seen = UI.ShowMenu, nil
        UI.ShowMenu = function(_, entries) seen = entries end
        STUB.Script(btn, "OnClick")
        UI.ShowMenu = realMenu
        for _, m in ipairs(seen or {}) do if m.text == "Copy for the website" then return m end end
    end
    ns.Editor:ShowTab("attendance")
    local viaAtt, viaLoot = menuHas(Att.exportBtn), menuHas(Loot.exportBtn)
    UI.CopyBox = function(title, body) copied = { title, body, (copied and copied[3] or 0) + 1 } end
    copied = nil
    if viaAtt then viaAtt.func() end
    if viaLoot then viaLoot.func() end
    UI.CopyBox = realCopy
    check(viaAtt and viaLoot and copied and copied[3] == 2, "export: it's in the Export menu of Attendance and of Loot")
    -- saved for a helper program at logout: an officer's computer only
    ns.db.export = nil
    Sync.AmOfficer = function() return false end
    check(Export:Save() == nil and ns.db.export == nil, "export: only an officer's computer keeps a copy")
    Sync.AmOfficer = function() return true end
    local keptL, keptS = G.loot, G.sessions
    G.loot, G.sessions = {}, {}
    fresh()
    check(Export:Save() == nil and ns.db.export == nil, "export: (and not before there's anything to say)")
    G.loot, G.sessions = keptL, keptS
    fresh()
    STUB.Fire("PLAYER_LOGOUT")
    local saved = ns.db.export
    ns.db.guild = G
    check(saved and saved.v == 1 and saved.guild == ns.guildKey and saved.t == ns.Now() and saved.text:sub(1, #Export.MARK) == Export.MARK
        and saved.text:find("~17073~", 1, true), "export: logging out saves it in the saved file")
    ns.db.export = nil

    -- rosters from the website --------------------------------------------------------------------------
    G.rosters, G.selected = {}, nil
    STUB.printed = {}
    local n = Roster:Import("!pogroster:1!Sat Run~10~Raider01,Raider02, Newbie Pug:mage ;Raider03,Raider03,Other Pug~Raider04\n"
        .. "!pogroster:2!Future~10~Raider01~\n!pogroster:1!Second~40~Raider02~")
    local sat, second
    for _, r in pairs(G.rosters) do
        if r.name == "Sat Run" then sat = r elseif r.name == "Second" then second = r end
    end
    check(n == 2 and ns.Count(G.rosters) == 2 and sat and second, "import: one roster per line, a line in a format we don't know left out")
    check(sat and sat.size == 10 and sat.groups[1][1] == R1 and sat.groups[1][2] == R2 and sat.groups[1][3] == "Newbie Pug" and sat.groups[1][4] == nil
        and sat.groups[2][1] == R3 and sat.groups[2][2] == "Other Pug" and sat.groups[2][3] == nil and #sat.bench == 1 and sat.bench[1] == R4
        and sat.rev and sat.id, "import: groups and bench as the website had them, guild members by name, nobody twice")
    check(G.players["Newbie Pug"] and G.players["Newbie Pug"].manual and G.players["Newbie Pug"].class == "MAGE"
        and G.players["Other Pug"].manual and G.players["Other Pug"].class == nil and not G.players[R1].manual,
        "import: someone from outside the guild is added by hand, with a class when the website gives one")
    check(second and second.size == 40 and second.groups[1][1] == R2 and G.selected == second.id and Roster:Current() == second,
        "import: the last one imported is the one shown")
    check(printedContains("roster: 'Sat Run' imported, 6 players, 2 from outside the guild") and printedContains("roster: 'Second' imported, 1 player")
        and not printedContains("'Second' imported, 1 player,") and not printedContains("1 players"), "import: says what came in")
    -- the same run again, changed: the roster is replaced, not doubled
    local satId = sat.id
    n = Roster:Import("  !pogroster:1!Sat Run~10~Raider02;Raider01~  ")
    check(n == 1 and ns.Count(G.rosters) == 2 and sat.id == satId and sat.groups[1][1] == R2 and sat.groups[1][2] == nil and sat.groups[2][1] == R1
        and #sat.bench == 0 and G.selected == satId, "import: importing a run again replaces the roster of that name")
    -- more than fits: a sixth in a group and a third group of a 10 man
    n = Roster:Import("!pogroster:1!Big~10~A One,B Two,C Three,D Four,E Five,F Six;;Raider01~")
    local big
    for _, r in pairs(G.rosters) do if r.name == "Big" then big = r end end
    check(n == 1 and big and big.size == 20 and #big.groups[1] == 5 and big.bench[1] == "F Six" and #big.groups[2] == 0 and big.groups[3][1] == R1,
        "import: a sixth in a group goes to the bench, and the raid is as big as its groups need")
    n = Roster:Import("!pogroster:1!Odd~13~Raider01~")
    local odd
    for _, r in pairs(G.rosters) do if r.name == "Odd" then odd = r end end
    check(n == 1 and odd and odd.size == 10, "import: a size that isn't 10, 20 or 40 becomes the one that fits")
    -- not a roster
    local before = ns.Count(G.rosters)
    STUB.printed = {}
    check(Roster:Import("hello there") == 0 and Roster:Import("!pogroster:1!~10~Raider01~") == 0 and Roster:Import("!pogroster:1!Empty~10~ , ;~") == 0
        and Roster:Import("!pogroster:1!NoGroups~10") == 0 and Roster:Import(nil) == 0 and ns.Count(G.rosters) == before
        and printedContains("that isn't a roster from the website"), "import: anything else is turned away, with a word on why")
    -- from the Rosters menu: a box to paste into
    ns.Editor:ShowTab("roster")
    local entry
    for _, m in ipairs(Roster:RosterEntries()) do if m.text == "Import from the website" then entry = m end end
    check(entry ~= nil and Roster.rosterBtn ~= nil, "import: it's in the Rosters menu")
    if entry then entry.func() end
    STUB.Advance(0)
    local prompt = UI.promptFrame
    check(prompt and prompt:IsShown() and prompt.label:GetText():find("Paste the roster", 1, true), "import: the menu opens a box to paste into")
    prompt.box:SetText("!pogroster:1!Pasted~20~Raider01,Raider02~Raider03")
    STUB.Script(prompt.box, "OnEnterPressed")
    local pasted
    for _, r in pairs(G.rosters) do if r.name == "Pasted" then pasted = r end end
    check(pasted and pasted.size == 20 and pasted.groups[1][2] == R2 and pasted.bench[1] == R3 and Roster.nameBox:GetText() == "Pasted",
        "import: pasting and Enter makes the roster and shows it")

    for _, name in ipairs({ "Newbie Pug", "Other Pug", "A One", "B Two", "C Three", "D Four", "E Five", "F Six", "Puggo Stranger" }) do G.players[name] = nil end
    Att.keyCache = nil
    local store = Sync:Store("loot")
    if store then for id in pairs(G.loot) do store[id] = nil end end
    local nights = Sync:Store("nights")
    if nights then for id in pairs(G.sessions) do nights[id] = nil end end
    G.loot, G.sessions, G.activeSession, G.rosters, G.selected = keepLoot, keepSessions, keepActive, keepRosters, keepSelected
    G.lootMinQuality = keepMin
    STUB.roster, STUB.instance, STUB.isLeader = keepRaid, keepInstance, keepLeader
    Sync.AmOfficer = realAm
    Sync.index = nil
    fresh()
    ns.Editor:ShowTab("home")
end)()

-- who owns which alt is worked out once and kept until a shared record changes (Jake, 0.21.1: "the addon is
-- using ~100mb of memory": the Attendance page and the website export read every profile for every name)
;(function()
    local P, Sync, Att = ns.Profiles, ns.Sync, ns.Attendance
    local G = ns.db.guild
    local now = ns.Now()
    local A, B, C = "Claima-Realm", "Claimb-Realm", "Claimc-Realm"
    local function put(id, chars, rev, deleted)
        return Sync:Apply(Sync.collections.profile, { id = id, author = id, by = id, rev = rev, t = now, chars = chars, ed = 77, deleted = deleted })
    end
    local realClaims, built = P.Claims, 0
    P.Claims = function(self, ...)
        local kept = self.claims
        local map = realClaims(self, ...)
        if self.claims ~= kept then built = built + 1 end
        return map
    end
    P.claims = nil
    check(put(A, A .. "," .. B, now) and put(B, A .. "," .. B, now), "claims: two characters that list each other")
    built = 0
    local first = P:Claims()
    check(built == 1 and first[B] and first[B][1] == A and first[A][1] == B, "claims: read through once")
    for _ = 1, 50 do P:Linked(A) P:Linked(B) P:Linked(C) end
    check(built == 1 and P:Claims() == first, "claims: asking again reads nothing through (" .. built .. ")")
    check(#P:Linked(A) == 2 and P:Linked(A)[2] == B and #P:Linked(C) == 1, "claims: who is linked still comes out right")
    -- a new record: worked out again, once, and the answer moves on
    local gen = Sync.gen
    check(put(C, A .. "," .. C, now) and put(A, A .. "," .. B .. "," .. C, now + 1) and Sync.gen == gen + 2, "claims: a stored record moves the count on")
    built = 0
    check(#P:Linked(A) == 3 and #P:Linked(C) == 2 and built == 1 and P:Claims() ~= first, "claims: a new record is seen straight away (" .. built .. ")")
    -- one that isn't stored (an older copy) changes nothing
    gen = Sync.gen
    check(not put(C, C, now - 5) and Sync.gen == gen, "claims: a record turned down leaves the count alone")
    -- withdrawn: gone from the answer
    check(put(C, A .. "," .. C, now + 2, true), "claims: a record withdrawn")
    built = 0
    check(#P:Linked(A) == 2 and P:Claims()[A][2] == nil and built == 1, "claims: a withdrawn record stops counting")
    -- clearing out old records, and another guild, start afresh too
    gen = Sync.gen
    Sync:Pruned()
    check(Sync.gen == gen + 1, "claims: a clear-out moves the count on")
    local kept = P:Claims()
    local realStore = Sync.Store
    local other = {}
    Sync.Store = function(self, name) if name == "profile" then return other end return realStore(self, name) end
    check(next(P:Claims()) == nil and P:Claims() ~= kept, "claims: another guild's records aren't answered from ours")
    Sync.Store = realStore
    check(P:Claims()[B] ~= nil, "claims: and ours are back")
    -- a night's credit for a whole raid reads the profiles through once
    local s = { id = "claimnight", name = "Claims", start = now - 7200, stop = now - 3600, lastSnap = now - 3600, lastSeen = now - 3600, snaps = 10,
        present = {}, firstAt = {}, lastAt = {}, benchSnaps = {}, bosses = {}, overrides = {} }
    for i = 1, 30 do
        local n = ("Raider%02d-Realm"):format(i)
        s.present[n], s.firstAt[n], s.lastAt[n] = 10, s.start, s.stop
    end
    P.claims = nil
    built = 0
    for n in pairs(s.present) do Att:Credit(s, n) Att:Status(s, n) end
    check(built <= 1, "claims: credit for thirty players reads the profiles through once (" .. built .. ")")
    P.Claims = realClaims
    local store = Sync:Store("profile")
    store[A], store[B], store[C] = nil, nil, nil
    P.claims = nil
    Sync.index = nil
end)()

return results
