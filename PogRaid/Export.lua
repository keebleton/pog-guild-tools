-- Attendance and loot for the officers' website (0.21.1, Jake: "attendance and
-- loot ... flow into the officer website"). The addon can't reach the web, so
-- it writes the facts out as text: an officer copies it from Export > "Copy
-- for the website" (Attendance or Loot) and pastes it into the site, and the
-- same text is saved in PogRaidDB.export at logout for a helper program to
-- pick up later.
--
-- The rules stay here, not on the site: nights are the merged ones
-- (Attendance:Sessions), credit and status are worked out (late, early, said
-- so, bench, overrides), and loot is the log as shown (Loot:Entries, one line
-- per drop). Every night and item carries its id, so the site can take the
-- same export twice.
--
--   !pogdata:1!<guild>~<exported at>~<addon version>~<days covered>
--   N~<night id>~<start>~<stop or empty>~<name>~<Boss:1:seconds/...> (1 = kill, seconds after the start)
--   A~<night id>~<player>~<credit 0 to 100>~<status>
--   L~<entry id>~<time>~<player>~<item id>~<item name>~<quality>~<boss>~<night id>~<tag>~<first owner if it changed hands>~<1 if still with the looter>
--   P~<player>~<CLASS>~<1 in the guild, 0 not>~<attendance last 4 weeks>~<last 8>~<all> (0 to 100)
--   E~<number of lines before this one>
-- Times are unix seconds. Free text has "~" and line breaks taken out.
local _, ns = ...

local Export = {}
ns.Export = Export

Export.MARK = "!pogdata:1!"
Export.DAYS = 90

local function clean(v)
    return (tostring(v == nil and "" or v):gsub("[~%c]", " "))
end
local function pct(v) return math.floor((v or 0) * 100 + 0.5) end

function Export:Text(days)
    local Att, Loot = ns.Attendance, ns.Loot
    local g = ns.db and ns.db.guild
    if not g or not Att or not Loot then return "" end
    days = days or Export.DAYS
    local now = ns.Now()
    local cutoff = now - days * 86400
    local lines = { Export.MARK .. table.concat({ clean(ns.guildKey), now, clean(ns.VERSION), days }, "~") }
    local people, order = {}, {}
    local function person(name)
        if name and not people[name] then
            people[name] = true
            order[#order + 1] = name
        end
    end
    for _, s in ipairs(Att:Sessions()) do
        if s.start >= cutoff then
            local bosses = {}
            for _, b in ipairs(s.bosses or {}) do
                bosses[#bosses + 1] = ("%s:%d:%d"):format((clean(b.name or "?"):gsub("[:/]", " ")), b.success and 1 or 0,
                    math.max(0, (b.t or s.start) - s.start))
            end
            lines[#lines + 1] = table.concat({ "N", clean(s.id), s.start, s.stop or "", clean(s.name), table.concat(bosses, "/") }, "~")
            local names = Att:SessionNames(s)
            table.sort(names)
            for _, name in ipairs(names) do
                person(name)
                lines[#lines + 1] = table.concat({ "A", clean(s.id), clean(name), pct(Att:Credit(s, name)), clean(Att:Status(s, name)) }, "~")
            end
        end
    end
    for _, e in ipairs(Loot:Entries()) do
        if (e.t or 0) >= cutoff then
            person(e.player)
            lines[#lines + 1] = table.concat({ "L", clean(e.id), e.t, clean(e.player), e.itemID or 0, clean(Loot.ItemName(e.link) or ""),
                e.quality or "", clean(e.boss), clean(Loot:NightOf(e)), clean(e.tag), clean(e.was),
                Loot:WithLooter(e) and 1 or 0 }, "~")
        end
    end
    table.sort(order)
    local sum = Att:Summary()
    for _, name in ipairs(order) do
        local p = g.players[name]
        local r = sum.byName[name]
        lines[#lines + 1] = table.concat({ "P", clean(name), clean(p and p.class), (p and p.inGuild) and 1 or 0,
            pct(r and r.last4), pct(r and r.last8), pct(r and r.all) }, "~")
    end
    lines[#lines + 1] = "E~" .. #lines
    return table.concat(lines, "\n")
end

-- Kept in the saved file for a helper program: an officer's computer only, and only once there's something to say.
function Export:Save()
    local db = ns.db
    if not db or not db.guild or not ns.Sync or not ns.Sync:AmOfficer() then return end
    if not next(db.guild.sessions or {}) and not next(db.guild.loot or {}) then return end
    db.export = { v = 1, t = ns.Now(), guild = ns.guildKey, text = self:Text() }
    return db.export
end

function Export:Copy()
    ns.UI.CopyBox("For the website (attendance and loot, last " .. Export.DAYS .. " days)", self:Text())
end
