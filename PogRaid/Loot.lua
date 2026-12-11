-- PogRaid loot log: who got what, from which boss, on which night.
--
-- Loot is caught from every place the client reports it (boss loot event,
-- loot roll history, chat loot messages) because Forever's loot system is
-- not confirmed yet; the same item for the same player within two minutes
-- is one entry. It records while an attendance night is recording.
--
-- Since 0.21.0 officers share the log (`loot` records, see "Sharing between
-- officers" below): every officer in the raid records, and the copies of one
-- drop show as one entry on everyone's screen.
--
-- Layout (same grid as the other tabs):
--   [search players/items]  [All nights v]                 [Options]
--   [status line         ]  [N items, M players ..................]
--   [All players         ]  [Date  Player  Item          Boss  Tag]
--   [players ...         ]  [ ...                                 ]
--   [Add loot            ]  [                     [CSV][Discord]  ]
local ADDON, ns = ...
local UI = ns.UI

local Loot = {}
ns.Loot = Loot

local PAD, GAP, TITLE_H, BAR_H = 12, 8, 30, 26
local FRAME_W, FRAME_H = 902, 608
local LEFT_W = 262
local RX = PAD + LEFT_W + PAD
local RW = FRAME_W - RX - PAD
local ROW1_Y = TITLE_H
local ROW2_Y = ROW1_Y + BAR_H + GAP
local LIST_Y = ROW2_Y + BAR_H + GAP
local BOTTOM_Y = FRAME_H - PAD - BAR_H
local LIST_H = BOTTOM_Y - GAP - LIST_Y
local ROW_H = 22

Loot.DEDUPE_SECONDS = 120
Loot.NIGHT_SLACK = 1800  -- loot this long before or after a night still belongs to it
Loot.AWARD_WINDOW = 600  -- an item given out by the council: its loot line may come this much later (or earlier)
-- a looter may hand an item over long after the boss (at the end of the night): how far back a trade looks
Loot.TRADE_WINDOW = 6 * 3600
Loot.BOSS_WINDOW = 600   -- loot this soon after a kill is credited to that boss

Loot.TAGS = {
    { key = "ms",   label = "Main spec",    short = "MS" },
    { key = "os",   label = "Off spec",     short = "OS" },
    { key = "alt",  label = "Alt",          short = "Alt" },
    { key = "de",   label = "Disenchanted", short = "DE" },
    { key = "bank", label = "Guild bank",   short = "Bank" },
}
local TAG = {}
for _, t in ipairs(Loot.TAGS) do TAG[t.key] = t end

local QUALITY_BY_COLOR = {
    ["9d9d9d"] = 0, ["ffffff"] = 1, ["1eff00"] = 2, ["0070dd"] = 3, ["a335ee"] = 4, ["ff8000"] = 5,
    ["e6cc80"] = 6, ["00ccff"] = 7,
}
local QUALITY_NAMES = { [2] = "Uncommon", [3] = "Rare", [4] = "Epic" }

local function G() return ns.db.guild end
local function display(name) return name and Ambiguate(name, "short") end

local function secret(v)
    return issecretvalue and issecretvalue(v) or false
end

local function classColor(name)
    local p = G().players[name]
    local c = p and p.class and RAID_CLASS_COLORS and RAID_CLASS_COLORS[p.class]
    if c then return c.r, c.g, c.b end
    return 0.75, 0.75, 0.78
end

function Loot.ItemID(link)
    return tonumber(link and link:match("item:(%d+)"))
end

function Loot.ItemName(link)
    return link and link:match("|h%[(.-)%]|h") or link
end

function Loot.Quality(link)
    local hex = link and link:match("|c%x%x(%x%x%x%x%x%x)")
    local q = hex and QUALITY_BY_COLOR[hex:lower()] or tonumber(link and link:match("|cnIQ(%d+):"))
    if q then return q end
    local id = Loot.ItemID(link)
    if id and C_Item and C_Item.GetItemQualityByID then
        local ok, quality = pcall(C_Item.GetItemQualityByID, id)
        if ok then return quality end
    end
end

------------------------------------------------------------------------
-- Recording
------------------------------------------------------------------------
-- Of two copies of one drop, the one an officer changed last is the one that counts (`ed`: a tag, a new
-- owner, a delete, an award by the council), so a decision wins over the copies nobody touched, even one
-- written down a moment after it; the same on every computer.
local function newer(a, b)
    local ea, eb = a.ed or 0, b.ed or 0
    if ea ~= eb then return ea > eb end
    local ra, rb = a.rev or 0, b.rev or 0
    if ra ~= rb then return ra > rb end
    return tostring(a.id) < tostring(b.id)
end

-- Who the drop first went to: a copy given to someone else since still belongs with the others.
local function first(e) return e.was or e.player or "?" end

-- The log, newest first. Two officers who both saw a drop each wrote it down: the same item for the same
-- player within DEDUPE_SECONDS is one drop, shown once. Deleted copies take part, so deleting one copy
-- deletes the drop and doesn't bring another officer's copy up in its place.
function Loot:Entries()
    local byKey = {}
    for _, e in pairs(G().loot) do
        local k = first(e) .. "\0" .. tostring(e.itemID)
        local list = byKey[k]
        if not list then
            list = {}
            byKey[k] = list
        end
        list[#list + 1] = e
    end
    local out = {}
    for _, list in pairs(byKey) do
        if #list > 1 then
            table.sort(list, function(a, b)
                if (a.t or 0) ~= (b.t or 0) then return (a.t or 0) < (b.t or 0) end
                return tostring(a.id) < tostring(b.id)
            end)
        end
        local i = 1
        while i <= #list do
            local best, from = list[i], list[i].t or 0
            local j = i + 1
            while j <= #list and (list[j].t or 0) - from <= Loot.DEDUPE_SECONDS do
                if newer(list[j], best) then best = list[j] end
                j = j + 1
            end
            if not best.deleted then out[#out + 1] = best end
            i = j
        end
    end
    table.sort(out, function(a, b)
        if a.t ~= b.t then return a.t > b.t end
        return a.id > b.id
    end)
    return out
end

-- Most recent boss killed on the active night, if it was recent enough.
local function recentBoss(s)
    if not s or not s.bosses then return nil end
    for i = #s.bosses, 1, -1 do
        local b = s.bosses[i]
        if b.success then
            if ns.Now() - b.t <= Loot.BOSS_WINDOW then return b.name end
            return nil
        end
    end
end

-- Loot is only logged automatically for guild members, so pugs in the group
-- are skipped (Add loot still takes anyone). Until the guild roster has been
-- read once nobody is known yet, so everyone counts.
function Loot.FromGuild(key)
    if not G().scanned then return true end
    local p = G().players[key]
    return p ~= nil and p.inGuild == true
end

-- Someone in our raid group, guild or not (0.21.1: an item handed straight to a pug used to go unrecorded).
function Loot.InRaid(name)
    if not name or not (IsInRaid and IsInRaid()) then return false end
    for i = 1, GetNumGroupMembers() do
        local n = GetRaidRosterInfo(i)
        if n and ns.SameName(n, name) then return true end
    end
    return false
end

-- Who the master looter is, or nil (another loot method, or a client that doesn't say).
function Loot.MasterLooter()
    local ok, method, party, raid
    if GetLootMethod then
        ok, method, party, raid = pcall(GetLootMethod)
    elseif C_PartyInfo and C_PartyInfo.GetLootMethod then
        ok, method, party, raid = pcall(C_PartyInfo.GetLootMethod)
    end
    if not ok or secret(method) or secret(party) or secret(raid) then return nil end
    local master = Enum and Enum.LootMethod and Enum.LootMethod.Masterlooter or 2
    if method ~= "master" and method ~= master then return nil end
    local name
    if type(raid) == "number" and raid > 0 then
        name = GetRaidRosterInfo(raid)
    elseif party == 0 then
        name = ns.PlayerName()
    elseif type(party) == "number" then
        name = UnitName("party" .. party)
    end
    if not name or secret(name) then return nil end
    return name
end

-- Still with whoever picked it up? A drop the master looter looted, that nobody has handed on, given to
-- someone, tagged or otherwise had a say on since. Those are the ones a night can end with by mistake
-- (Jake's first raid: everything sat under the looter's name). Any officer's copy of the drop knowing it
-- was the looter's is enough.
function Loot:WithLooter(e)
    -- (handing it on, a tag, an award: each is an officer's say, and stamps `ed`)
    if not e or e.deleted or e.ed then return false end
    if e.held then return true end
    for _, o in pairs(G().loot) do
        if o.held and o.itemID == e.itemID and first(o) == e.player and math.abs((o.t or 0) - (e.t or 0)) <= Loot.DEDUPE_SECONDS then
            return true
        end
    end
    return false
end

-- The items of a night (or of them all) still with the looter, newest first.
function Loot:Leftovers(nightId)
    local out = {}
    for _, e in ipairs(self:Entries()) do
        if self:WithLooter(e) and (not nightId or self:NightOf(e) == nightId) then out[#out + 1] = e end
    end
    return out
end

-- The night is over: say so if the looter still has things to their name.
function Loot:Remind(s)
    local left = s and self:Leftovers(s.id) or {}
    if #left == 0 then return 0 end
    local who = {}
    for _, e in ipairs(left) do who[e.player] = (who[e.player] or 0) + 1 end
    for name, n in pairs(who) do
        ns.Print(("loot: %d item%s still down as %s's, who picked %s up as master looter. Trade %s on, or set who got %s in Raid > Loot.")
            :format(n, n == 1 and " is" or "s are", display(name) or name, n == 1 and "it" or "them", n == 1 and "it" or "them", n == 1 and "it" or "them"))
    end
    return #left
end

-- The one place new loot lands. Returns the entry, or nil if skipped.
function Loot:Record(player, link, source, boss)
    if not player or not link or secret(player) or secret(link) then return nil end
    local s = ns.Attendance:Active()
    if not s then return nil end
    local itemID = Loot.ItemID(link)
    if not itemID then return nil end
    local quality = Loot.Quality(link)
    if quality and quality < (G().lootMinQuality or 3) then return nil end
    local key = ns.Attendance:Key(player)
    if not Loot.FromGuild(key) and not Loot.InRaid(player) then return nil end
    local now = ns.Now()
    local looter = Loot.MasterLooter()
    local held = looter ~= nil and ns.Attendance:Key(looter) == key
    -- already written down: by us from another source, or by another officer whose copy has reached us. One
    -- an officer deleted or gave to someone else counts too, or the next report of the same drop would put
    -- it back.
    -- An item the council gave out is in the log from the moment of the decision: the game's loot line for
    -- it, whenever the master looter hands it over, is that entry (once), not a second item.
    for _, e in pairs(G().loot) do
        local age = now - (e.t or 0)
        local awarded = e.aw and not e.matched and age >= 0 and age <= Loot.AWARD_WINDOW
        if first(e) == key and e.itemID == itemID and (math.abs(age) <= Loot.DEDUPE_SECONDS or awarded) then
            if e.aw then e.matched = true end
            if not e.deleted and boss and not e.boss then
                e.boss = boss
                ns.Touch(e)
                self:Share(e)
                self:Changed()
            end
            return nil
        end
    end
    local e = { id = ns.NewId(), t = now, player = key, itemID = itemID, link = link, quality = quality,
        boss = boss or recentBoss(s), sessionId = s.id, tag = "ms", source = source, held = held or nil }
    ns.Touch(e)
    G().loot[e.id] = e
    self:Share(e)
    self:Changed()
    return e
end

function Loot:AddManual(player, link, tag)
    local itemID = Loot.ItemID(link)
    if not itemID then
        ns.Print("loot: shift-click the item into the box so it is a real item link")
        return nil
    end
    local s = ns.Attendance:Active() or ns.Attendance:Viewing() or ns.Attendance:Sessions()[1]
    local e = { id = ns.NewId(), t = ns.Now(), player = ns.Attendance:Key(player), itemID = itemID, link = link,
        quality = Loot.Quality(link), sessionId = s and s.id, tag = TAG[tag] and tag or "ms", source = "manual" }
    ns.Touch(e)
    G().loot[e.id] = e
    self:Share(e)
    self:Changed()
    return e
end

-- An officer's own change to an entry: it counts over any untouched copy of the drop.
local function edited(e)
    e.ed = math.max(ns.Now(), (e.ed or 0) + 1)
    ns.Touch(e)
end

function Loot:SetTag(e, tag)
    e.tag = tag
    edited(e)
    self:Share(e)
    self:Changed()
end

-- The council gives `link` to `player` as `tag`. If the master looter already handed it over, that entry
-- gets the tag; else it's written down now, and the loot line to come is taken as this entry (Loot:Record).
function Loot:Award(player, link, tag)
    local itemID = Loot.ItemID(link)
    if not itemID or not player or not TAG[tag] then return nil end
    local key = ns.Attendance:Key(player)
    local now = ns.Now()
    for _, e in ipairs(self:Entries()) do
        if e.player == key and e.itemID == itemID and math.abs(now - e.t) <= Loot.AWARD_WINDOW then
            if e.tag ~= tag then self:SetTag(e, tag) end
            return e
        end
    end
    local s = ns.Attendance:Active()
    local e = { id = ns.NewId(), t = now, player = key, itemID = itemID, link = link, quality = Loot.Quality(link),
        boss = recentBoss(s), sessionId = s and s.id, tag = tag, source = "council", aw = true, ed = now }
    ns.Touch(e)
    G().loot[e.id] = e
    self:Share(e)
    self:Changed()
    return e
end

function Loot:Reassign(e, player)
    local to = ns.Attendance:Key(player)
    if to == e.player then return end
    -- who it first went to stays on the entry: another officer's copy of the drop still names them
    e.was = e.was or e.player
    e.player = to
    edited(e)
    self:Share(e)
    self:Changed()
end

function Loot:Delete(e)
    e.deleted = true
    edited(e)
    self:Share(e)
    self:Changed()
end

------------------------------------------------------------------------
-- Trades (0.21.1). With plain master loot the looter picks everything up
-- and trades each item to whoever won the roll, and the game's loot line
-- only ever names the looter (Jake, after the first raid: "doesnt look
-- like the true recipients were tracked"). A trade is only seen by the two
-- in it, so this works when one of them is an officer with the addon,
-- which the master looter is.
------------------------------------------------------------------------
-- An item of `from`'s in the log went to `to` in a trade: it's theirs now. Returns the entry, or nil when
-- the log has no such item under the giver's name (an ordinary trade).
function Loot:Traded(from, to, link)
    local itemID = Loot.ItemID(link)
    if not itemID or not from or not to then return nil end
    local giver, taker = ns.Attendance:Key(from), ns.Attendance:Key(to)
    if giver == taker then return nil end
    local now = ns.Now()
    local entries = self:Entries()
    -- two of one item in the looter's bags: the older one goes first
    local held
    for _, e in ipairs(entries) do
        local age = now - (e.t or 0)
        if e.player == giver and e.itemID == itemID and age >= 0 and age <= Loot.TRADE_WINDOW and (not held or e.t < held.t) then
            held = e
        end
    end
    if not held then return nil end
    -- the council already wrote it down for them: the looter's line was the same item
    for _, e in ipairs(entries) do
        if e ~= held and e.aw and not e.matched and e.player == taker and e.itemID == itemID and now - (e.t or 0) <= Loot.TRADE_WINDOW then
            e.matched = true
            self:Delete(held)
            return e
        end
    end
    self:Reassign(held, taker)
    ns.Print(("loot: %s is now down as %s's"):format(held.link or "the item", display(taker) or taker))
    return held
end

-- What is in the trade window right now: who with, what we give and what we get. The seventh slot isn't
-- traded (it's for enchanting).
function Loot:TradeSnapshot()
    if not GetTradePlayerItemLink then return end
    local first, last = UnitName("NPC")
    if not first or secret(first) or secret(last) then return end
    local t = { who = (last and last ~= "") and (first .. " " .. last) or first, give = {}, get = {} }
    for i = 1, 6 do
        local a = GetTradePlayerItemLink(i)
        if a and not secret(a) then t.give[#t.give + 1] = a end
        local b = GetTradeTargetItemLink and GetTradeTargetItemLink(i)
        if b and not secret(b) then t.get[#t.get + 1] = b end
    end
    self.trade = t
end

-- The trade went through: every item that changed hands and is in the log changes owner there too.
function Loot:TradeDone()
    local t = self.trade
    self.trade = nil
    if not t then return end
    local me = ns.PlayerName()
    for _, link in ipairs(t.give) do self:Traded(me, t.who, link) end
    for _, link in ipairs(t.get) do self:Traded(t.who, me, link) end
end

------------------------------------------------------------------------
-- Sharing between officers (`loot` records, 0.21.0). Jake: "i want the
-- officer workflow to be very streamlined for us and very accurate".
-- One record per entry, same id. Only an officer's writes are taken, like
-- the nights, so nobody else's addon can add to the log or change it. The
-- item travels as its ID; the link is made again on arrival.
------------------------------------------------------------------------
-- set once the whole addon has loaded, so the order files load in doesn't matter
local Sync

function Loot:ToRecord(e)
    return { id = e.id, author = e.rec or Sync:Me(), t = e.t, deleted = e.deleted or nil, player = e.player, was = e.was,
        item = e.itemID, q = e.quality, boss = e.boss, night = e.sessionId, tag = e.tag, ed = e.ed, aw = e.aw or nil }
end

-- Officers only: others' addons wouldn't take it. A log kept by a raid leader who isn't one stays on their
-- computer.
function Loot:Share(e)
    if not Sync or not Sync:GuildName() or not Sync:AmOfficer() then return end
    local rec = Sync:Write("loot", self:ToRecord(e))
    if not rec then return end
    -- the revision everyone else sees, so we all pick the same copy of a drop
    e.rev, e.rec, e.shared = rec.rev, rec.author, true
    return rec
end

function Loot.LinkFor(id)
    local link = ns.Gear and ns.Gear.Link and ns.Wishlist and ns.Wishlist.MakeLink and ns.Gear.Link(id)
    return link or ("|Hitem:%d|h[Item %d]|h"):format(id, id)
end

-- Another officer's entry, or their change to one of ours.
function Loot:FromRecord(rec)
    local cur = G().loot[rec.id]
    if cur and rec.by == Sync:Me() then return end -- our own change: we already have it
    local e = cur or { id = rec.id, source = "shared" }
    e.t, e.player, e.was, e.itemID = rec.t, rec.player or e.player, rec.was, rec.item or e.itemID
    e.quality, e.boss, e.sessionId, e.tag = rec.q, rec.boss, rec.night, rec.tag
    e.deleted = rec.deleted or nil
    e.ed, e.aw = rec.ed, rec.aw or nil
    e.rec, e.rev, e.by, e.shared = rec.author, rec.rev, rec.by, true
    if e.itemID and (not e.link or Loot.ItemID(e.link) ~= e.itemID) then e.link = Loot.LinkFor(e.itemID) end
    G().loot[e.id] = e
    self:Changed()
end

-- What we logged and never shared (made an officer since, or logged before the guild was known) goes out
-- once, a little after login.
function Loot:ShareMissed()
    if not Sync or not Sync:GuildName() or not Sync:AmOfficer() then return 0 end
    local n = 0
    for _, e in pairs(G().loot) do
        if not e.shared and not e.deleted and e.t and e.itemID and e.player then
            if self:Share(e) then n = n + 1 end
        end
    end
    return n
end

local function sane(rec, fields)
    for f, max in pairs(fields) do
        local v = rec[f]
        if v ~= nil and (type(v) ~= "string" or #v > max) then return false end
    end
    return true
end

local function registerSync()
    Sync = ns.Sync
    Sync:Register({
        name = "loot", code = "z", order = 4,
        fields = { "player", "was", "item", "q", "boss", "night", "tag", "ed", "aw" },
        numeric = { item = true, q = true, ed = true },
        bool = { aw = true },
        perRecord = true,
        valid = function(rec)
            if not Sync:IsOfficer(rec.by) then return false end
            if #rec.id > 80 or not sane(rec, { player = 60, was = 60, boss = 80, night = 80, tag = 8 }) then return false end
            if rec.q ~= nil and (type(rec.q) ~= "number" or rec.q < 0 or rec.q > 9) then return false end
            if rec.deleted then return true end
            return rec.player ~= nil and rec.player ~= "" and type(rec.item) == "number" and rec.item > 0
                and rec.item < 1e7 and rec.item == math.floor(rec.item) and (rec.tag == nil or TAG[rec.tag] ~= nil)
        end,
        prune = function(store)
            local cutoff = ns.Now() - ns.Attendance.KEEP
            for id, rec in pairs(store) do
                if rec.t < cutoff then store[id] = nil end
            end
        end,
        expired = function(rec, now) return rec.t < (now or ns.Now()) - ns.Attendance.KEEP end,
        onChange = function(rec) Loot:FromRecord(rec) end,
    })
end

ns.On("ADDON_LOADED", function(name)
    if name == ADDON and not Sync then registerSync() end
end)

-- Chat loot messages, matched with the client's own localized formats.
local function toPattern(fmt)
    if not fmt then return nil end
    local p = fmt:gsub("([%(%)%.%+%-%*%?%[%]%^%$])", "%%%1")
    p = p:gsub("%%s", "(.+)"):gsub("%%d", "(%%d+)")
    return "^" .. p .. "$"
end

function Loot:ChatPatterns()
    if self.patterns then return self.patterns end
    local list = {}
    local function add(fmt, self_)
        local p = toPattern(fmt)
        if p then list[#list + 1] = { p = p, self = self_ } end
    end
    -- multiple-count formats first, or "x2" would stick to the item. Not the
    -- "You receive item:" lines (LOOT_ITEM_PUSHED_SELF): those are quest
    -- rewards, vendor buys and things made in your bags, never a drop.
    add(LOOT_ITEM_MULTIPLE, false)
    add(LOOT_ITEM_SELF_MULTIPLE, true)
    add(LOOT_ITEM, false)
    add(LOOT_ITEM_SELF, true)
    self.patterns = list
    return list
end

-- "Name receives loot: [item]." -> name, link (nil if not a loot line).
function Loot:ParseChat(msg)
    if type(msg) ~= "string" or secret(msg) then return nil end
    for _, pat in ipairs(self:ChatPatterns()) do
        local a, b = msg:match(pat.p)
        if a then
            if pat.self then return ns.PlayerName(), a end
            return a, b
        end
    end
end

function Loot:OnChat(msg)
    local player, link = self:ParseChat(msg)
    if player then self:Record(player, link, "chat") end
end

------------------------------------------------------------------------
-- Summaries
------------------------------------------------------------------------
function Loot:Changed()
    self.counts = nil
    if self.page and self.page:IsVisible() then self:Refresh() end
    -- (a file added in 0.21.0: not there for someone who updated and only reloaded)
    local C = ns.Council
    if C and C.page and C.page:IsVisible() then C:Refresh() end
end

-- Per player: main spec items and all items over the last 8 nights, and
-- their most recent item.
-- The night an entry belongs to, as the attendance list shows it. Two officers recording one raid make two
-- nights of which one shows, and loot the other officer logged carries the id of the one that doesn't.
function Loot:NightOf(e)
    local sessions = ns.Attendance:Sessions()
    local shown = self.shown
    if not shown or shown.list ~= sessions then
        shown = { list = sessions, ids = {} }
        for _, s in ipairs(sessions) do shown.ids[s.id] = true end
        self.shown = shown
    end
    if e.sessionId and shown.ids[e.sessionId] then return e.sessionId end
    for _, s in ipairs(sessions) do
        local stop = s.stop or s.lastSnap or s.start
        if e.t >= s.start - Loot.NIGHT_SLACK and e.t <= stop + Loot.NIGHT_SLACK then return s.id end
    end
    return e.sessionId
end

function Loot:Counts()
    if self.counts then return self.counts end
    local recent = {}
    for i, s in ipairs(ns.Attendance:Sessions()) do
        if i > 8 then break end
        recent[s.id] = true
    end
    local counts = {}
    for _, e in ipairs(self:Entries()) do
        local c = counts[e.player]
        if not c then
            c = { ms = 0, total = 0, last = e }
            counts[e.player] = c
        end
        local night = self:NightOf(e)
        if night and recent[night] then
            c.total = c.total + 1
            if e.tag == "ms" then c.ms = c.ms + 1 end
        end
    end
    self.counts = counts
    return counts
end

function Loot:Filtered()
    local out = {}
    local q = self.search and self.search ~= "" and self.search:lower()
    for _, e in ipairs(self:Entries()) do
        local ok = (not self.night or self:NightOf(e) == self.night) and (not self.player or e.player == self.player)
        if ok and q then
            ok = display(e.player):lower():find(q, 1, true) or (Loot.ItemName(e.link) or ""):lower():find(q, 1, true)
        end
        if ok then out[#out + 1] = e end
    end
    return out
end

local function nightName(id)
    local s = id and G().sessions[id]
    return s and (date("%a %m/%d", s.start) .. " " .. s.name) or ""
end

function Loot:CSV()
    local lines = { "Date,Player,Item,Item ID,Boss,Tag,Night" }
    for _, e in ipairs(self:Filtered()) do
        local item = (Loot.ItemName(e.link) or ""):gsub(",", "")
        lines[#lines + 1] = ("%s,%s,%s,%d,%s,%s,%s"):format(date("%Y-%m-%d", e.t), display(e.player), item, e.itemID,
            (e.boss or ""):gsub(",", ""), TAG[e.tag] and TAG[e.tag].short or "", (nightName(self:NightOf(e)):gsub(",", "")))
    end
    return table.concat(lines, "\n")
end

function Loot:DiscordText()
    local title = self.night and nightName(self.night) or "all nights"
    local lines = { ("**Loot, %s**"):format(title) }
    for _, e in ipairs(self:Filtered()) do
        local tag = TAG[e.tag] and TAG[e.tag].short or ""
        lines[#lines + 1] = ("%s: %s (%s)%s"):format(display(e.player), Loot.ItemName(e.link), tag,
            e.boss and (", " .. e.boss) or "")
    end
    return table.concat(lines, "\n")
end

------------------------------------------------------------------------
-- UI
------------------------------------------------------------------------
local COLS = {
    { key = "date",   label = "Date",   x = 8,   w = 70 },
    { key = "player", label = "Player", x = 84,  w = 106 },
    { key = "item",   label = "Item",   x = 196, w = 238 },
    { key = "boss",   label = "Boss",   x = 440, w = 110 },
    { key = "tag",    label = "Tag",    x = -10, w = 40, right = true },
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

function Loot:Build(page)
    self.page = page

    -- Row 1
    local search = UI.EditBox(page, LEFT_W, BAR_H)
    search:SetPoint("TOPLEFT", PAD, -ROW1_Y)
    search.placeholder = UI.Text(search, 11)
    search.placeholder:SetPoint("LEFT", 8, 0)
    search.placeholder:SetTextColor(0.45, 0.45, 0.5)
    search.placeholder:SetText("Search players or items")
    search:SetScript("OnTextChanged", function(box)
        self.search = box:GetText()
        search.placeholder:SetShown(self.search == "")
        self.tableOffset = 0
        self:Refresh()
    end)
    search:SetScript("OnEnterPressed", search.ClearFocus)
    self.searchBox = search
    self.nightBtn = UI.Button(page, "All nights", 220, BAR_H, function(b) UI.ShowMenu(b, self:NightMenu()) end)
    UI.DropArrow(self.nightBtn)
    self.nightBtn:SetPoint("TOPLEFT", RX, -ROW1_Y)
    local opts = UI.Button(page, "Options", 92, BAR_H, function(b) UI.ShowMenu(b, self:OptionsMenu()) end)
    UI.DropArrow(opts)
    opts:SetPoint("TOPRIGHT", page, "TOPRIGHT", -PAD, -ROW1_Y)

    -- Row 2
    self.status = UI.Text(page, 11)
    self.status:SetPoint("LEFT", page, "TOPLEFT", PAD + 2, -(ROW2_Y + BAR_H / 2))
    self.status:SetTextColor(0.6, 0.6, 0.65)

    -- Players list
    local list = CreateFrame("Frame", nil, page)
    list:SetPoint("TOPLEFT", PAD, -LIST_Y)
    list:SetSize(LEFT_W, LIST_H)
    UI.Card(list)
    self.listHint = UI.ScrollHint(list, 2, 2)
    list:EnableMouseWheel(true)
    list:SetScript("OnMouseWheel", function(_, d)
        self.listOffset = (self.listOffset or 0) - d * 3
        self:RefreshPlayers()
    end)
    self.playerRows = {}
    self.listVisible = math.floor((LIST_H - 4) / ROW_H)
    for i = 1, self.listVisible do
        local row = CreateFrame("Button", nil, list)
        row:SetSize(LEFT_W - 4, ROW_H)
        row:SetPoint("TOPLEFT", 2, -2 - (i - 1) * ROW_H)
        row.sel = row:CreateTexture(nil, "BACKGROUND")
        row.sel:SetAllPoints()
        UI.SelBar(row.sel, 0.18)
        local hl = row:CreateTexture(nil, "HIGHLIGHT")
        hl:SetAllPoints()
        UI.Hover(hl, 0.06)
        row.label = UI.Text(row, 12)
        row.label:SetPoint("LEFT", 8, 0)
        row.label:SetPoint("RIGHT", -40, 0)
        row.label:SetJustifyH("LEFT")
        row.label:SetWordWrap(false)
        row:SetScript("OnClick", function(r)
            self.player = r.playerKey
            self.tableOffset = 0
            self:Refresh()
        end)
        self.playerRows[i] = row
    end

    -- Table
    local tbl = CreateFrame("Frame", nil, page)
    tbl:SetPoint("TOPLEFT", RX, -LIST_Y)
    tbl:SetSize(RW, LIST_H)
    UI.Card(tbl)
    self.tableArt = ns.Art and ns.Art.Page("loot", tbl) -- faint game art (Art.PAGES)
    self.tableHint = UI.ScrollHint(tbl, 2 + ROW_H + 2, 2)
    tbl:EnableMouseWheel(true)
    tbl:SetScript("OnMouseWheel", function(_, d)
        self.tableOffset = (self.tableOffset or 0) - d * 3
        self:RefreshTable()
    end)
    self.table = tbl
    local head = CreateFrame("Frame", nil, tbl)
    head:SetPoint("TOPLEFT", 2, -2)
    head:SetSize(RW - 4, ROW_H)
    local line = head:CreateTexture(nil, "ARTWORK")
    line:SetPoint("BOTTOMLEFT")
    line:SetPoint("BOTTOMRIGHT")
    line:SetHeight(1)
    UI.Line(line, 0.06)
    for _, col in ipairs(COLS) do
        local fs = UI.SectionTitle(head, col.label, UI.COLUMN_SIZE)
        place(fs, head, col)
    end
    self.rows = {}
    self.tableVisible = math.floor((LIST_H - 4 - ROW_H) / ROW_H)
    for i = 1, self.tableVisible do
        local row = CreateFrame("Button", nil, tbl)
        row:SetSize(RW - 4, ROW_H)
        row:SetPoint("TOPLEFT", 2, -2 - i * ROW_H)
        row:RegisterForClicks("RightButtonUp")
        local stripe = row:CreateTexture(nil, "BACKGROUND")
        stripe:SetAllPoints()
        stripe:SetColorTexture(1, 1, 1, i % 2 == 0 and 0.025 or 0)
        local hl = row:CreateTexture(nil, "HIGHLIGHT")
        hl:SetAllPoints()
        UI.Hover(hl, 0.06)
        row.cells = {}
        for c, col in ipairs(COLS) do
            local fs = UI.Text(row, c == 3 and 12 or 11)
            fs:SetWordWrap(false)
            place(fs, row, col)
            row.cells[col.key] = fs
        end
        row:SetScript("OnClick", function(r) if r.entry then UI.ShowMenu(r, self:EntryMenu(r.entry)) end end)
        row:SetScript("OnEnter", function(r)
            if r.entry and GameTooltip then
                UI.ItemTip(r, r.entry.link)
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

    -- Bottom row
    local add = UI.Button(page, "Add loot", LEFT_W, BAR_H, function() self:PromptAdd() end)
    add:SetPoint("TOPLEFT", PAD, -BOTTOM_Y)
    -- one Export menu (CSV and Discord were two buttons: UI experiment)
    self.exportBtn = UI.Button(page, "Export", 92, BAR_H, function(b)
        UI.ShowMenu(b, {
            { text = "Export", header = true },
            { text = "Copy for the website", func = function() if ns.Export then ns.Export:Copy() end end },
            { text = "Copy for Discord", func = function() UI.CopyBox("Loot for Discord", self:DiscordText()) end },
            { text = "Copy as CSV", func = function() UI.CopyBox("Loot (CSV, paste into a spreadsheet)", self:CSV()) end },
        })
    end)
    UI.DropArrow(self.exportBtn)
    self.exportBtn:SetPoint("TOPRIGHT", page, "TOPRIGHT", -PAD, -BOTTOM_Y)
end

-- Manual entry: item first (shift-click it in), then who got it.
function Loot:PromptAdd()
    UI.Prompt(self.table, 0, -ROW_H, "Shift-click the item, then Enter", "", function(link)
        if not Loot.ItemID(link) then
            ns.Print("loot: shift-click the item into the box so it is a real item link")
            return
        end
        C_Timer.After(0, function()
            UI.Prompt(self.table, 0, -ROW_H, "Who received " .. (Loot.ItemName(link) or "it") .. "?",
                self.player and display(self.player) or "", function(name)
                    local clean = ns.Codec.CleanText(name, ns.Codec.MAX_NAME)
                    if clean ~= "" then self:AddManual(clean, link) end
                end)
        end)
    end)
end

-- Shift-clicking an item while the prompt has focus puts the link there.
if hooksecurefunc and ChatEdit_InsertLink then
    hooksecurefunc("ChatEdit_InsertLink", function(text)
        local p = UI.promptFrame
        if p and p:IsShown() and p.box:HasFocus() and text then p.box:Insert(text) end
    end)
end

function Loot:EntryMenu(e)
    local menu = { { text = Loot.ItemName(e.link) or "Item", header = true } }
    for _, t in ipairs(Loot.TAGS) do
        menu[#menu + 1] = { text = (e.tag == t.key and "> " or "   ") .. t.label, func = function() self:SetTag(e, t.key) end }
    end
    menu[#menu + 1] = { text = "Give to someone else...", func = function()
        UI.Prompt(self.table, 0, -ROW_H, "Who has it now?", "", function(name)
            local clean = ns.Codec.CleanText(name, ns.Codec.MAX_NAME)
            if clean ~= "" then self:Reassign(e, clean) end
        end)
    end }
    menu[#menu + 1] = { text = "Delete entry", color = { 0.95, 0.4, 0.4 }, func = function() self:Delete(e) end }
    return menu
end

function Loot:NightMenu()
    local menu = { { text = "All nights", color = not self.night and UI.ACCENT or nil,
        func = function() self.night = nil; self:Refresh() end } }
    for i, s in ipairs(ns.Attendance:Sessions()) do
        if i > 18 then break end
        menu[#menu + 1] = { text = date("%a %m/%d", s.start) .. "  " .. s.name,
            color = self.night == s.id and UI.ACCENT or nil,
            func = function() self.night = s.id; self.tableOffset = 0; self:Refresh() end }
    end
    return menu
end

function Loot:OptionsMenu()
    local g = G()
    local menu = { { text = "Record items of at least", header = true } }
    for q = 2, 4 do
        menu[#menu + 1] = { text = ((g.lootMinQuality or 3) == q and "> " or "   ") .. QUALITY_NAMES[q] .. " quality",
            func = function() g.lootMinQuality = q end }
    end
    return menu
end

function Loot:Refresh()
    if not self.page then return end
    local s = ns.Attendance:Active()
    self.status:SetText(s and ("|cff66dd77Recording|r loot for " .. s.name) or "Not recording")
    self.nightBtn:SetLabel(self.night and nightName(self.night) or "All nights")
    local rows = self:Filtered()
    self:RefreshPlayers()
    self:RefreshTable()
end

function Loot:RefreshPlayers()
    -- counts within the current night filter (and search), all players
    local per, order = {}, {}
    local keepPlayer = self.player
    self.player = nil
    local rows = self:Filtered()
    self.player = keepPlayer
    for _, e in ipairs(rows) do
        if not per[e.player] then
            per[e.player] = 0
            order[#order + 1] = e.player
        end
        per[e.player] = per[e.player] + 1
    end
    table.sort(order, function(a, b)
        if per[a] ~= per[b] then return per[a] > per[b] end
        return a < b
    end)
    self.listOffset = math.max(0, math.min(self.listOffset or 0, #order + 1 - self.listVisible))
    self.listHint:Set(self.listOffset, self.listVisible, #order + 1)
    for i, row in ipairs(self.playerRows) do
        local idx = i + self.listOffset
        if idx == 1 then
            row.playerKey = nil
            row.label:SetText("All players")
            row.label:SetTextColor(UI.ACCENT[1], UI.ACCENT[2], UI.ACCENT[3])
            row.sel:SetShown(self.player == nil)
            row:Show()
        elseif order[idx - 1] then
            local k = order[idx - 1]
            row.playerKey = k
            row.label:SetText(display(k))
            row.label:SetTextColor(classColor(k))
            row.sel:SetShown(self.player == k)
            row:Show()
        else
            row.playerKey = nil
            row:Hide()
        end
    end
end

function Loot:RefreshTable()
    local rows = self:Filtered()
    self.tableOffset = math.max(0, math.min(self.tableOffset or 0, #rows - self.tableVisible))
    self.tableHint:Set(self.tableOffset, self.tableVisible, #rows)
    for i, row in ipairs(self.rows) do
        local e = rows[i + self.tableOffset]
        row.entry = e
        if e then
            row.cells.date:SetText(date("%m/%d", e.t))
            row.cells.date:SetTextColor(0.6, 0.6, 0.65)
            row.cells.player:SetText(display(e.player))
            row.cells.player:SetTextColor(classColor(e.player))
            -- an item this computer had never seen when the entry arrived: its name has come in since
            if e.link and e.link:find("[Loading...]", 1, true) then e.link = Loot.LinkFor(e.itemID) end
            row.cells.item:SetText(e.link)
            row.cells.boss:SetText(e.boss or "")
            row.cells.boss:SetTextColor(0.7, 0.7, 0.75)
            local tag = TAG[e.tag]
            if self:WithLooter(e) then
                -- picked up by the master looter and not handed on (or settled) yet
                row.cells.tag:SetText("Held")
                row.cells.tag:SetTextColor(1.00, 0.62, 0.20)
            else
                row.cells.tag:SetText(tag and tag.short or "")
                local off = e.tag ~= "ms"
                row.cells.tag:SetTextColor(off and 0.6 or 0.4, off and 0.6 or 0.85, off and 0.65 or 0.45)
            end
            row:Show()
        else
            row:Hide()
        end
    end
    if #rows == 0 then
        local anything = #self:Entries() > 0
        self.empty:SetText(anything and "Nothing matches these filters." or
            "No loot yet.")
    end
    self.empty:SetShown(#rows == 0)
    if self.tableArt then self.tableArt:SetSparse(#rows == 0) end -- an empty card shows its whole picture
end

------------------------------------------------------------------------
-- Events, tab
------------------------------------------------------------------------
-- The log keeps a year, like the shared nights.
function Loot:Prune()
    local cutoff = ns.Now() - ns.Attendance.KEEP
    local log = G().loot
    for id, e in pairs(log) do
        if (e.t or 0) < cutoff then log[id] = nil end
    end
    self.counts = nil
end
ns.On("PLAYER_LOGIN", function()
    C_Timer.After(30, function() if ns.db then Loot:Prune() end end)
    C_Timer.After(45, function() if ns.db and ns.db.guild then Loot:ShareMissed() end end)
end)

ns.On("CHAT_MSG_LOOT", function(msg) Loot:OnChat(msg) end)

-- The trade window: what's in it is noted each time either side accepts (the items can't change after that
-- without the accept being taken back, and the window is empty by the time the game says the trade is
-- complete), and thrown away if the trade is called off.
ns.On("TRADE_SHOW", function() Loot.trade = nil end)
ns.On("TRADE_ACCEPT_UPDATE", function(mine, theirs)
    if mine == 1 or theirs == 1 then Loot:TradeSnapshot() end
end)
ns.On("TRADE_REQUEST_CANCEL", function() Loot.trade = nil end)
ns.On("UI_INFO_MESSAGE", function(a, b)
    local msg = type(b) == "string" and b or a
    if type(msg) ~= "string" or secret(msg) then return end
    if ERR_TRADE_COMPLETE and msg == ERR_TRADE_COMPLETE then
        Loot:TradeDone()
    elseif ERR_TRADE_CANCELLED and msg == ERR_TRADE_CANCELLED then
        Loot.trade = nil
    end
end)

-- Personal loot on modern clients: (encounterID, itemID, itemLink, quantity, playerName, className)
ns.On("ENCOUNTER_LOOT_RECEIVED", function(encounterID, _, itemLink, _, playerName)
    local boss
    if encounterID and not secret(encounterID) and EJ_GetEncounterInfo then
        local ok, name = pcall(EJ_GetEncounterInfo, encounterID)
        boss = ok and name or nil
    end
    Loot:Record(playerName, itemLink, "encounter", boss)
end)

-- Group loot rolls: the winner of each drop in the loot history.
ns.On("LOOT_HISTORY_UPDATE_DROP", function(encounterID, lootListID)
    if not (C_LootHistory and C_LootHistory.GetSortedInfoForDrop) then return end
    local ok, drop = pcall(C_LootHistory.GetSortedInfoForDrop, encounterID, lootListID)
    if not ok or type(drop) ~= "table" or not drop.winner then return end
    local boss
    local okE, enc = pcall(C_LootHistory.GetInfoForEncounter, encounterID)
    if okE and type(enc) == "table" then boss = enc.encounterName end
    Loot:Record(drop.winner.playerName, drop.itemHyperlink, "history", boss)
end)

ns.Editor:RegisterTab("loot", "Loot", 3,
    function(page) Loot:Build(page) end,
    function() Loot:Refresh() end, "raid")
