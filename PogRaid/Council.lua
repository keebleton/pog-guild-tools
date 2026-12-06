-- PogRaid loot council (0.21.0): who is due, at a glance, for officers.
--
-- Jake: "some kind of loot council tool that shows a lot of relevant data
-- regarding our raiders when making loot decisions. last few items received
-- and on what date, maybe a quick and easy way to see who hasnt received an
-- item in a while". Master loot, decided by the officers.
--
-- Everything a decision rests on comes from what officers' own games wrote
-- down (the loot log, the attendance nights). A raider needs no addon for any
-- of it. Their shared wishlist and worn gear are shown when there, as extras.
--
-- Layout (same grid as the other Raid pages):
--   [Shift-click an item here            ][Clear]        [In the raid v]
--   [status line                                                        ]
--   [Player  Wish  Last main spec item  Date  Raids since  Attend  Items][ picked player:  ]
--   [ ... most due first                                                ][ attendance,     ]
--   [                                                                   ][ wearing, recent ]
--   [                                                                   ][ loot, Give as.. ]
local ADDON, ns = ...
local UI = ns.UI

local Council = {}
ns.Council = Council

local PAD, GAP, TITLE_H, BAR_H = 12, 8, 30, 26
local FRAME_W, FRAME_H = 902, 608
local SIDE_W = 264
local TW = FRAME_W - 2 * PAD - SIDE_W - PAD
local SX = PAD + TW + PAD
local ROW1_Y = TITLE_H
local ROW2_Y = ROW1_Y + BAR_H + GAP
local LIST_Y = ROW2_Y + BAR_H + GAP
local LIST_H = FRAME_H - PAD - LIST_Y
local ROW_H = 22
local IN = 10            -- the side card's inner margin
local LINE_H = 18

Council.RECENT = 8       -- lines of recent loot for the picked player

local function G() return ns.db.guild end
local function display(name) return name and Ambiguate(name, "short") end

local function classColor(name)
    local p = G().players[name]
    local c = p and p.class and RAID_CLASS_COLORS and RAID_CLASS_COLORS[p.class]
    if c then return c.r, c.g, c.b end
    return 0.75, 0.75, 0.78
end

local function pct(v) return ("%d%%"):format(math.floor((v or 0) * 100 + 0.5)) end

------------------------------------------------------------------------
-- Who, and what we know about them
------------------------------------------------------------------------
-- Everyone in our raid group, by their guild name.
function Council:InRaid()
    local out = {}
    if not (IsInRaid and IsInRaid()) then return out end
    for i = 1, GetNumGroupMembers() do
        local name = GetRaidRosterInfo(i)
        if name then out[#out + 1] = ns.Attendance:Key(name) end
    end
    return out
end

-- "raid" (who's here) or "all" (everyone with a night or an item to their name). Until picked: the raid
-- while we're in one.
function Council:Scope()
    if self.scope then return self.scope end
    return (IsInRaid and IsInRaid()) and "raid" or "all"
end

-- On their shared wishlist? true / false, or nil when they share none (no addon, or nothing on it).
function Council:Wants(name, itemID)
    local rec = (ns.Sync:Store("wish") or {})[name]
    if not rec or rec.deleted or not rec.ids then return nil end
    for _, id in ipairs(ns.Crafting.Unpack(rec.ids)) do
        if id == itemID then return true end
    end
    return false
end

-- What they wear where this item would go: a list of links (two for rings and trinkets), or nil when they
-- share no gear or the item isn't something worn.
function Council:Worn(name, itemID)
    local D = ns.Wishlist
    local slots = D and D.EquipSlots and D.EquipSlots(D.EquipLoc(itemID))
    local rec = ns.Gear and ns.Gear:Record(name)
    if not slots or not rec then return nil end
    local ids, out = ns.Gear.Unpack(rec.items), {}
    for _, slot in ipairs(slots) do
        if ids[slot] then out[#out + 1] = ns.Gear.Link(ids[slot]) end
    end
    return out
end

-- Most due first. With an item picked, whoever has it on their wishlist comes first. Then: the most raids
-- attended since their last main spec item (all their raids, for someone who has never had one), then the
-- older item, then the better attendance.
local function moreDue(a, b)
    if (a.wants == true) ~= (b.wants == true) then return a.wants == true end
    if a.since ~= b.since then return a.since > b.since end
    local ta, tb = a.last and a.last.t or 0, b.last and b.last.t or 0
    if ta ~= tb then return ta < tb end
    if a.att8 ~= b.att8 then return a.att8 > b.att8 end
    return a.name < b.name
end

-- One row per raider: { name, items (their loot, newest first), last (their newest main spec item), since
-- (raids attended since then), att4, att8, ms (main spec items over the last 8 nights), wants }.
function Council:Rows()
    local Loot, Att = ns.Loot, ns.Attendance
    local names, set = {}, {}
    local function add(n)
        if n and not set[n] then
            set[n] = true
            names[#names + 1] = n
        end
    end
    for _, n in ipairs(self:InRaid()) do add(n) end
    local entries = Loot:Entries()
    local sum = Att:Summary()
    if self:Scope() == "all" then
        for n in pairs(sum.byName) do add(n) end
        for _, e in ipairs(entries) do add(e.player) end
    end
    local by = {}
    for _, e in ipairs(entries) do
        local list = by[e.player]
        if not list then
            list = {}
            by[e.player] = list
        end
        list[#list + 1] = e
    end
    local sessions = Att:Sessions() -- newest first
    local counts = Loot:Counts()
    local itemID = self.item and self.item.id
    local rows = {}
    for _, name in ipairs(names) do
        local items = by[name] or {}
        local last
        for _, e in ipairs(items) do
            if e.tag == "ms" then
                last = e
                break
            end
        end
        local since = 0
        for _, s in ipairs(sessions) do
            if last and s.start <= last.t then break end
            if Att:Credit(s, name) > 0 then since = since + 1 end
        end
        local a = sum.byName[name]
        local r = { name = name, items = items, last = last, since = since, att4 = a and a.last4 or 0,
            att8 = a and a.last8 or 0, ms = counts[name] and counts[name].ms or 0 }
        if itemID then r.wants = self:Wants(name, itemID) end
        rows[#rows + 1] = r
    end
    table.sort(rows, moreDue)
    return rows
end

-- The item being decided (a link), or nil for the plain "who is due" list.
function Council:SetItem(link)
    local id = ns.Loot.ItemID(link)
    self.item = id and { id = id, link = link:match("|c.-|h|r") or link:match("|H.-|h.-|h") or link } or nil
    if id then self.note = nil end
    self.offset = 0
    self:Refresh()
    return self.item
end

function Council:Picked()
    for _, r in ipairs(self.data or {}) do
        if r.name == self.sel then return r end
    end
    return self.data and self.data[1]
end

-- Give the item to the picked raider: in the loot log at once, with its tag, for every officer.
function Council:Award(tag)
    local r = self:Picked()
    if not r or not self.item or not ns.Sync:AmOfficer() then return nil end
    local label
    for _, t in ipairs(ns.Loot.TAGS) do
        if t.key == tag then label = t.label end
    end
    if not label then return nil end
    local link = self.item.link
    local e = ns.Loot:Award(r.name, link, tag)
    if not e then return nil end
    self.note = ("%s: %s, %s"):format(link, display(r.name), label:lower())
    self.sel = r.name
    self.item = nil
    self:Refresh()
    return e
end

------------------------------------------------------------------------
-- UI
------------------------------------------------------------------------
local COLS = {
    { key = "player", label = "Player",              x = 8,   w = 128 },
    { key = "wish",   label = "Wish",                x = 140, w = 44 },
    { key = "item",   label = "Last main spec item", x = 188, w = 176 },
    { key = "date",   label = "Date",                x = 368, w = 44 },
    { key = "since",  label = "Raids since",         x = 416, w = 74 },
    { key = "att",    label = "Attend",              x = 494, w = 50 },
    { key = "ms",     label = "Items",               x = -10, w = 40, right = true },
}

local function place(fs, parent, col)
    fs:ClearAllPoints()
    fs:SetWidth(col.w)
    if col.right then
        fs:SetPoint("RIGHT", parent, "RIGHT", col.x, 0)
        fs:SetJustifyH("RIGHT")
    else
        fs:SetPoint("LEFT", parent, "LEFT", col.x, 0)
        fs:SetJustifyH("LEFT")
    end
end

function Council:ScopeMenu()
    local now = self:Scope()
    local function pick(key)
        self.scope = key
        self.offset = 0
        self:Refresh()
    end
    return {
        { text = "Show", header = true },
        { text = "In the raid", color = now == "raid" and UI.ACCENT or nil, func = function() pick("raid") end },
        { text = "All raiders", color = now == "all" and UI.ACCENT or nil, func = function() pick("all") end },
    }
end

function Council:OtherMenu()
    local menu = { { text = "Give as", header = true } }
    for _, t in ipairs(ns.Loot.TAGS) do
        if t.key ~= "ms" then menu[#menu + 1] = { text = t.label, func = function() self:Award(t.key) end } end
    end
    return menu
end

function Council:Build(page)
    self.page = page

    self.locked = UI.Text(page, 12)
    self.locked:SetPoint("TOP", 0, -(LIST_Y + 40))
    self.locked:SetTextColor(0.6, 0.6, 0.65)
    self.locked:SetText("The loot council is for officers.")

    local body = CreateFrame("Frame", nil, page)
    body:SetAllPoints()
    self.body = body

    -- Row 1: the item
    local clearW = 70
    local box = UI.EditBox(body, TW - clearW - GAP, BAR_H)
    box:SetPoint("TOPLEFT", PAD, -ROW1_Y)
    box.hint = UI.Text(box, 12)
    box.hint:SetPoint("LEFT", 8, 0)
    box.hint:SetPoint("RIGHT", -8, 0)
    box.hint:SetJustifyH("LEFT")
    box.hint:SetWordWrap(false)
    box:SetScript("OnTextChanged", function(b) b.hint:SetShown(b:GetText() == "") end)
    box:SetScript("OnEnterPressed", function(b)
        local text = b:GetText()
        b:SetText("")
        b:ClearFocus()
        if ns.Loot.ItemID(text) then self:SetItem(text) end
    end)
    box:SetScript("OnEnter", function(b)
        if self.item and GameTooltip then
            UI.ItemTip(b, self.item.link)
            GameTooltip:Show()
        end
    end)
    box:SetScript("OnLeave", function() if GameTooltip then GameTooltip:Hide() end end)
    self.box = box
    self.clearBtn = UI.Button(body, "Clear", clearW, BAR_H, function()
        self.note = nil
        self:SetItem(nil)
    end)
    self.clearBtn:SetPoint("TOPLEFT", PAD + TW - clearW, -ROW1_Y)
    self.scopeBtn = UI.Button(body, "In the raid", SIDE_W, BAR_H, function(b) UI.ShowMenu(b, self:ScopeMenu()) end)
    UI.DropArrow(self.scopeBtn)
    self.scopeBtn:SetPoint("TOPLEFT", SX, -ROW1_Y)

    -- Row 2
    self.status = UI.Text(body, 11)
    self.status:SetPoint("LEFT", body, "TOPLEFT", PAD + 2, -(ROW2_Y + BAR_H / 2))
    self.status:SetTextColor(0.6, 0.6, 0.65)

    -- Table
    local tbl = CreateFrame("Frame", nil, body)
    tbl:SetPoint("TOPLEFT", PAD, -LIST_Y)
    tbl:SetSize(TW, LIST_H)
    UI.Card(tbl)
    self.tableHint = UI.ScrollHint(tbl, 2 + ROW_H + 2, 2)
    tbl:EnableMouseWheel(true)
    tbl:SetScript("OnMouseWheel", function(_, d)
        self.offset = (self.offset or 0) - d * 3
        self:RefreshTable()
    end)
    self.table = tbl
    local head = CreateFrame("Frame", nil, tbl)
    head:SetPoint("TOPLEFT", 2, -2)
    head:SetSize(TW - 4, ROW_H)
    local line = head:CreateTexture(nil, "ARTWORK")
    line:SetPoint("BOTTOMLEFT")
    line:SetPoint("BOTTOMRIGHT")
    line:SetHeight(1)
    UI.Line(line, 0.06)
    for _, col in ipairs(COLS) do
        place(UI.SectionTitle(head, col.label, UI.COLUMN_SIZE), head, col)
    end
    self.rows = {}
    self.visible = math.floor((LIST_H - 4 - ROW_H) / ROW_H)
    for i = 1, self.visible do
        local row = CreateFrame("Button", nil, tbl)
        row:SetSize(TW - 4, ROW_H)
        row:SetPoint("TOPLEFT", 2, -2 - i * ROW_H)
        local stripe = row:CreateTexture(nil, "BACKGROUND")
        stripe:SetAllPoints()
        stripe:SetColorTexture(1, 1, 1, i % 2 == 0 and 0.025 or 0)
        row.sel = row:CreateTexture(nil, "BORDER")
        row.sel:SetAllPoints()
        UI.SelBar(row.sel, 0.18)
        local hl = row:CreateTexture(nil, "HIGHLIGHT")
        hl:SetAllPoints()
        UI.Hover(hl, 0.06)
        row.cells = {}
        for _, col in ipairs(COLS) do
            local fs = UI.Text(row, col.key == "player" and 12 or 11)
            fs:SetWordWrap(false)
            place(fs, row, col)
            row.cells[col.key] = fs
        end
        row:SetScript("OnClick", function(r)
            if not r.data then return end
            self.sel = r.data.name
            self:RefreshTable()
            self:RefreshSide()
        end)
        row:SetScript("OnEnter", function(r)
            if r.data and r.data.last and GameTooltip then
                UI.ItemTip(r, r.data.last.link)
                GameTooltip:Show()
            end
        end)
        row:SetScript("OnLeave", function() if GameTooltip then GameTooltip:Hide() end end)
        self.rows[i] = row
    end
    self.empty = UI.Text(tbl, 11)
    self.empty:SetPoint("TOP", 0, -ROW_H - 24)
    self.empty:SetTextColor(0.55, 0.55, 0.6)
    self.empty:SetJustifyH("CENTER")

    -- The picked player
    local side = CreateFrame("Frame", nil, body)
    side:SetPoint("TOPLEFT", SX, -LIST_Y)
    side:SetSize(SIDE_W, LIST_H)
    UI.Card(side)
    self.side = side
    side.name = UI.Text(side, 14)
    side.name:SetPoint("TOPLEFT", IN, -IN)
    side.name:SetPoint("RIGHT", -IN, 0)
    side.name:SetJustifyH("LEFT")
    side.name:SetWordWrap(false)
    side.sub = UI.Text(side, 11)
    side.sub:SetPoint("TOPLEFT", IN, -IN - 20)
    side.sub:SetTextColor(0.6, 0.6, 0.65)
    -- label on the left, value on the right; placed as they're filled (some only show with an item)
    side.facts = {}
    for i = 1, 6 do
        local f = { label = UI.Text(side, 11), value = UI.Text(side, 11) }
        f.label:SetTextColor(0.6, 0.6, 0.65)
        f.label:SetJustifyH("LEFT")
        f.value:SetJustifyH("RIGHT")
        f.value:SetWordWrap(false)
        f.value:SetWidth(SIDE_W - 2 * IN)
        side.facts[i] = f
    end
    side.lootTitle = UI.SectionTitle(side, "Recent loot", UI.COLUMN_SIZE)
    side.loot = {}
    for i = 1, Council.RECENT do
        local row = CreateFrame("Button", nil, side)
        row:SetSize(SIDE_W - 2 * IN, LINE_H)
        row.date = UI.Text(row, 11)
        row.date:SetPoint("LEFT", 0, 0)
        row.date:SetWidth(38)
        row.date:SetJustifyH("LEFT")
        row.date:SetTextColor(0.6, 0.6, 0.65)
        row.tag = UI.Text(row, 11)
        row.tag:SetPoint("RIGHT", 0, 0)
        row.tag:SetWidth(32)
        row.tag:SetJustifyH("RIGHT")
        row.item = UI.Text(row, 11)
        row.item:SetPoint("LEFT", 40, 0)
        row.item:SetPoint("RIGHT", -34, 0)
        row.item:SetJustifyH("LEFT")
        row.item:SetWordWrap(false)
        row:SetScript("OnEnter", function(r)
            if r.entry and GameTooltip then
                UI.ItemTip(r, r.entry.link, "ANCHOR_LEFT")
                GameTooltip:Show()
            end
        end)
        row:SetScript("OnLeave", function() if GameTooltip then GameTooltip:Hide() end end)
        side.loot[i] = row
    end
    side.none = UI.Text(side, 11)
    side.none:SetTextColor(0.55, 0.55, 0.6)
    side.none:SetText("Nothing in the log.")
    local otherW = 76
    side.give = UI.Button(side, "Give as main spec", SIDE_W - 2 * IN - otherW - GAP, BAR_H, function() self:Award("ms") end)
    side.give:SetPoint("BOTTOMLEFT", IN, IN)
    if side.give.SetPrimary then side.give:SetPrimary() end
    side.other = UI.Button(side, "Other", otherW, BAR_H, function(b) UI.ShowMenu(b, self:OtherMenu()) end)
    UI.DropArrow(side.other)
    side.other:SetPoint("BOTTOMRIGHT", -IN, IN)
end

function Council:Refresh()
    if not self.page then return end
    local officer = ns.Sync:AmOfficer() and true or false
    self.locked:SetShown(not officer)
    self.body:SetShown(officer)
    if not officer then return end
    self.data = self:Rows()
    local scope = self:Scope()
    self.scopeBtn:SetLabel(scope == "raid" and "In the raid" or "All raiders")
    self.box.hint:SetText(self.item and self.item.link or "Shift-click an item here")
    if self.item then
        self.box.hint:SetTextColor(1, 1, 1)
    else
        self.box.hint:SetTextColor(0.45, 0.45, 0.5)
    end
    self.box.hint:SetShown(self.box:GetText() == "")
    self.clearBtn:SetShown(self.item ~= nil)
    local status
    if self.item then
        local n = 0
        for _, r in ipairs(self.data) do
            if r.wants == true then n = n + 1 end
        end
        status = n == 0 and "On nobody's shared wishlist here. Most due first."
            or (n == 1 and "On 1 wishlist here: first in the list." or ("On %d wishlists here: first in the list."):format(n))
    else
        status = self.note and ("Given. " .. self.note) or "Most due first: the most raids since a main spec item."
    end
    self.status:SetText(status)
    self:RefreshTable()
    self:RefreshSide()
end

function Council:RefreshTable()
    local data = self.data or {}
    self.offset = math.max(0, math.min(self.offset or 0, #data - self.visible))
    self.tableHint:Set(self.offset, self.visible, #data)
    local picked = self:Picked()
    for i, row in ipairs(self.rows) do
        local r = data[i + self.offset]
        row.data = r
        if r then
            local c = row.cells
            c.player:SetText(display(r.name))
            c.player:SetTextColor(classColor(r.name))
            c.wish:SetText(r.wants == true and "Wants" or "")
            c.wish:SetTextColor(UI.ACCENT[1], UI.ACCENT[2], UI.ACCENT[3])
            if r.last then
                c.item:SetText(r.last.link)
                c.item:SetTextColor(1, 1, 1)
                c.date:SetText(date("%m/%d", r.last.t))
            else
                c.item:SetText("Nothing yet")
                c.item:SetTextColor(0.55, 0.55, 0.6)
                c.date:SetText("")
            end
            c.date:SetTextColor(0.6, 0.6, 0.65)
            c.since:SetText(tostring(r.since))
            c.att:SetText(pct(r.att8))
            c.ms:SetText(tostring(r.ms))
            row.sel:SetShown(picked == r)
            row:Show()
        else
            row:Hide()
        end
    end
    if #data == 0 then
        self.empty:SetText(self:Scope() == "raid" and "You're not in a raid. Pick All raiders to see everyone."
            or "No raids or loot recorded yet.")
    end
    self.empty:SetShown(#data == 0)
end

function Council:RefreshSide()
    local side = self.side
    local r = self:Picked()
    side:SetShown(r ~= nil)
    if not r then return end
    local p = G().players[r.name]
    side.name:SetText(display(r.name))
    side.name:SetTextColor(classColor(r.name))
    side.sub:SetText(p and p.rank or (p and p.inGuild == false and "Left the guild") or "Not in the guild")
    local facts = {
        { "Attendance, 4 / 8 weeks", pct(r.att4) .. " / " .. pct(r.att8) },
        { "Main spec items, last 8 nights", tostring(r.ms) },
        { r.last and "Raids since the last one" or "Raids attended", tostring(r.since) },
    }
    if self.item then
        facts[#facts + 1] = { "Wishlist", r.wants == true and "Wants it" or (r.wants == false and "Not on it" or "None shared") }
        local worn = self:Worn(r.name, self.item.id)
        if not worn then
            facts[#facts + 1] = { "Wearing", "Not shared" }
        elseif #worn == 0 then
            facts[#facts + 1] = { "Wearing", "Nothing there" }
        else
            for i, link in ipairs(worn) do facts[#facts + 1] = { i == 1 and "Wearing" or "", link } end
        end
    end
    local y = IN + 44
    for i, f in ipairs(side.facts) do
        local fact = facts[i]
        f.label:SetShown(fact ~= nil)
        f.value:SetShown(fact ~= nil)
        if fact then
            f.label:ClearAllPoints()
            f.label:SetPoint("TOPLEFT", IN, -y)
            f.value:ClearAllPoints()
            f.value:SetPoint("TOPRIGHT", -IN, -y)
            f.label:SetText(fact[1])
            f.value:SetText(fact[2])
            -- a long item name keeps clear of its label
            local worn = fact[1] == "Wearing" or fact[1] == ""
            f.value:SetWidth(worn and SIDE_W - 2 * IN - 56 or SIDE_W - 2 * IN)
            y = y + LINE_H
        end
    end
    y = y + GAP
    side.lootTitle:ClearAllPoints()
    side.lootTitle:SetPoint("TOPLEFT", IN, -y)
    y = y + LINE_H
    for i, row in ipairs(side.loot) do
        local e = r.items[i]
        row.entry = e
        if e then
            row:ClearAllPoints()
            row:SetPoint("TOPLEFT", IN, -y)
            row.date:SetText(date("%m/%d", e.t))
            row.item:SetText(e.link)
            local tag
            for _, t in ipairs(ns.Loot.TAGS) do
                if t.key == e.tag then tag = t.short end
            end
            row.tag:SetText(tag or "")
            local off = e.tag ~= "ms"
            row.tag:SetTextColor(off and 0.6 or 0.4, off and 0.6 or 0.85, off and 0.65 or 0.45)
            row:Show()
            y = y + LINE_H
        else
            row:Hide()
        end
    end
    side.none:ClearAllPoints()
    side.none:SetPoint("TOPLEFT", IN, -y)
    side.none:SetShown(#r.items == 0)
    side.give:SetShown(self.item ~= nil)
    side.other:SetShown(self.item ~= nil)
end

------------------------------------------------------------------------
-- Events, tab
------------------------------------------------------------------------
-- Shift-clicking an item (in the loot window, a bag, chat) while the page is up and no chat box is open
-- picks it; with our box focused it always does.
if hooksecurefunc and ChatEdit_InsertLink then
    hooksecurefunc("ChatEdit_InsertLink", function(text)
        local box = Council.box
        if not box or not text or not Council.page:IsVisible() or not ns.Loot.ItemID(text) then return end
        local chatting = ChatEdit_GetActiveWindow and ChatEdit_GetActiveWindow()
        if box:HasFocus() or not chatting then
            box:SetText("")
            box:ClearFocus()
            Council:SetItem(text)
        end
    end)
end

local function redraw()
    if Council.page and Council.page:IsVisible() then Council:Refresh() end
end
ns.On("GROUP_ROSTER_UPDATE", redraw)

ns.Editor:RegisterTab("council", "Council", 3.5,
    function(page) Council:Build(page) end,
    function() Council:Refresh() end, "raid")
