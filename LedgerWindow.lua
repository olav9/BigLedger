-- The BigLedger window: entries grouped by item or by day, filtered to a day, a week, a month or
-- everything, for this character or all characters. Clicking a row opens its transactions.
-- Opened with /bl. Loaded after BigLedger.lua;
-- uses ns.EconomyCharacters, ns.char, ns.EntryName, ns.ItemIDFromLink, ns.ItemIDForName and ns.Money.

local ADDON, ns = ...

local WIDTH, HEIGHT = 860, 512
-- The top bar: first the time shown and whose data, then the filters or an item's bar, then the headers.
-- What every tab has is on the left, what only one tab has on the right.
local TOP_Y, BAR_Y, HEADER_Y = -33, -67, -102
local ROW_HEIGHT = 22
local ICON_SIZE = 18
local PORTRAIT_WIDTH = 64  -- the top bar starts to the right of the portrait
local QUESTION_MARK = 134400
local JUNK_ICON = "Interface\\Icons\\INV_Misc_Coin_01"
local ENCHANT_ICON = "Interface\\Icons\\Trade_Engraving"  -- an enchant traded
local GOLD_ICON = "Interface\\Icons\\INV_Misc_Coin_02"     -- gold traded with nothing back
local REPAIR_ICON = "Interface\\Icons\\Trade_BlackSmithing"

-- Rows that aren't items: enchants and gold from trades, and repairs. Their saved icon field (from an early version, with
-- broken paths) is ignored.
local function EntryIcon(e)
    return e.enchanted and ENCHANT_ICON or e.goldOnly and GOLD_ICON or e.kind == "repair" and REPAIR_ICON or nil
end
local TOOLTIP_MAX = 15
local DASH = "|cff606060-|r"

local PERIODS = {
    { key = "today", text = "Day", long = "Today" },
    { key = "week", text = "Week", long = "This week" },
    { key = "month", text = "Month", long = "This month" },
    { key = "all", text = "All", long = "All time" },
}

local CRAFT_TITLE_ROOM = 135  -- for an item's name on its page, beside the crafting cost and the event filter
local CRAFT_DAYS = ns.CRAFT_DAYS  -- the crafting cost is shown for the period and for this many days

-- Items: one row per item, in the selected period. History: one row per day, week or month, as the period
-- buttons say, over all time.
local VIEWS = {
    { key = "item", text = "Items" },
    { key = "day", text = "Events" },
}

-- Columns: x offset inside the row, width, justification, sort key. icon: the text leaves room for one.
local COLUMNS = {
    { text = "Item", x = 0, width = 250, justify = "LEFT", sort = "item", icon = true },
    { text = "Bought", x = 255, width = 60, justify = "RIGHT", sort = "bought" },
    { text = "Spent", x = 320, width = 135, justify = "RIGHT", sort = "spent" },
    { text = "Sold", x = 460, width = 60, justify = "RIGHT", sort = "sold" },
    { text = "Earned", x = 525, width = 135, justify = "RIGHT", sort = "earned" },
    { text = "Profit", x = 665, width = 140, justify = "RIGHT", sort = "profit" },
}

-- The transactions screen. "Amount" is what the entry added to or took from the profit.
local DETAIL_COLUMNS = {
    { text = "When", x = 6, width = 95, justify = "LEFT" },
    { text = "Event", x = 105, width = 90, justify = "LEFT" },
    { text = "Buyer / seller", mixedText = "Item", x = 200, width = 160, justify = "LEFT" },
    { text = "Count", x = 365, width = 50, justify = "RIGHT" },
    { text = "Each", x = 420, width = 125, justify = "RIGHT" },
    { text = "Fee", x = 550, width = 110, justify = "RIGHT" },
    { text = "Amount", x = 665, width = 140, justify = "RIGHT" },
}

local KIND_TEXT = {
    sale = "|cff40ff40Sold|r",
    purchase = "|cffff8040Bought|r",
    listing = "|cff80c0ffListed|r",
    expired = "|cffa0a0a0Expired|r",
    cancelled = "|cffa0a0a0Cancelled|r",
    disenchant = "|cffc080ffDisenchanted|r",
    trade = "|cffffd040Traded|r",
    repair = "|cffff8040Repaired|r",
}

local frame, scroll, content, totals, statsLine, emptyText, charButton, craftedCheck, scannedCheck
local periodButtons, viewButtons, headerButtons, rows = {}, {}, {}, {}
local periodNav   -- the arrows and name of the day, week or month shown
local viewedAt    -- start of the earlier one picked with the arrows, or nil for the current; not saved
local Refresh, ShowItem  -- defined below; the row and button handlers call them

-- The transactions screen: detail is the clicked row's { key, name, link, itemID, junk, mixed }, or nil
-- for the list. An item opened from the auction house or the crafting tab has auction (its item key)
-- instead of depending on the view. It may have period (e.g. "all" from an entry of a History row), which
-- applies on both tabs instead of the saved one until a period button is clicked. from: the item whose recipe it was opened
-- from as an ingredient, and backTab: the tab it was opened from, for Back.
local detail, detailBar, detailScroll, detailContent, detailTotals
local detailHeaders, detailRows = {}, {}
local listParts, detailParts = {}, {}  -- the frames that only belong to one of the two screens
local commonParts = {}                 -- those on both and on the crafting tab
local filterParts = {}                 -- the search box and category button: on both tabs' lists

local TABS = {
    { key = "ledger", text = "Ledger" },
    { key = "crafting", text = "Crafting" },  -- CraftingTab.lua
    { key = "disenchanting", text = "Disenchanting" },  -- DisenchantingTab.lua
    { key = "trades", text = "Trades" },  -- TradesTab.lua
    { key = "options", text = "Options" },
}
local tab = "ledger"
local optionsPage

local auctionItem              -- item key last opened at the auction house, until it closes
local openedByAuction = false  -- the window popped up for an item, so it closes with the auction house
local owners = {}  -- [entry] = character key, rebuilt on each refresh

-- Filters last for the session only, so the window never opens with a forgotten filter after a reload.
local searchText = ""    -- lower case
local category           -- nil for all, or { class = classID, subclass = subClassID or nil, text = label }
local hiddenKinds = {}   -- [kind] = true: the kinds of entry unticked in the ledger tab's event filter
local hiddenSources = {} -- [source] = true: the same for where they happened, "ah" or "vendor"
local categoryButton, categoryMenu, kindButton

local KIND_OPTIONS = {
    { text = "All events" },  -- ticks or unticks them all
    { kind = "purchase", text = "Bought" },
    { kind = "sale", text = "Sold" },
    { kind = "listing", text = "Listed" },
    { kind = "cancelled", text = "Cancelled" },
    { kind = "expired", text = "Expired" },
    { kind = "disenchant", text = "Disenchanted" },
    { kind = "trade", text = "Traded" },
    { kind = "repair", text = "Repaired" },
    { header = true, text = "Source" },
    { source = "ah", text = "Auction house", short = "AH" },
    { source = "vendor", text = "Vendor", short = "Vendor" },
}

-- Kinds without columns of their own: with only these ticked, the Bought and Spent columns show their count
-- and this amount instead.
local OTHER_KINDS = {
    listing = { text = "Asking price", field = "price" },
    cancelled = { text = "Deposit lost", field = "deposit" },
    expired = { text = "Deposit lost", field = "deposit" },
    disenchant = { text = "" },
    repair = { text = "Spent", field = "price" },
}

-- Auction house entries have the source "ah" or "mail". A disenchant or a trade has neither source, so it only
-- shows with both ticked.
local function IsHidden(e)
    if hiddenKinds[e.kind] then return true end
    if e.kind == "disenchant" or e.kind == "trade" then return next(hiddenSources) ~= nil end
    return hiddenSources[e.source == "vendor" and "vendor" or "ah"] or false
end

-- Tells whether to leave an entry out, or nil to show all. Only the ledger tab has this filter.
local function KindFilter()
    return tab == "ledger" and (next(hiddenKinds) or next(hiddenSources)) and IsHidden or nil
end

-- With only OTHER_KINDS ticked, the header of their amount: empty if they don't share one. Otherwise nil.
local function OtherAmountText()
    if not (hiddenKinds.purchase and hiddenKinds.sale) then return end
    local text
    for kind, other in pairs(OTHER_KINDS) do
        if not hiddenKinds[kind] then
            if text and text ~= other.text then return "" end
            text = other.text
        end
    end
    return text
end

-- Whether every kind the sell-through needs is shown.
local function ShowsAuctionEnds()
    return not KindFilter()
        or not (hiddenKinds.sale or hiddenKinds.cancelled or hiddenKinds.expired or hiddenSources.ah)
end

-- The event filter's button: the ticked event, or how many are, after the source if only one is ticked:
-- "3 events", "Vendor only", "AH: Sold", "AH: 3 events".
local function KindFilterText()
    local count, text, sources, source = 0, nil, 0, nil
    for _, option in ipairs(KIND_OPTIONS) do
        if option.kind and not hiddenKinds[option.kind] then count, text = count + 1, option.text end
        if option.source and not hiddenSources[option.source] then sources, source = sources + 1, option.short end
    end
    if count == 0 or sources == 0 then return "No events" end
    local all = not next(hiddenKinds)
    if sources == 1 and all then return source .. " only" end
    text = all and KIND_OPTIONS[1].text or count == 1 and text or (count .. " events")
    return sources == 1 and (source .. ": " .. text) or text
end

local function Settings()
    BigLedgerDB.window = BigLedgerDB.window or {}
    local s = BigLedgerDB.window
    s.period = s.period or "today"
    s.sort = s.sort or "recent"
    s.view = s.view or "item"
    if s.desc == nil then s.desc = true end
    if s.followAuction == nil then s.followAuction = true end  -- show the item open at the auction house
    if s.craftedOnly == nil then s.craftedOnly = true end  -- the crafting tab lists only items that were crafted
    -- The price source for estimates, a key of ns.PRICE_SOURCES. It used to be a checkbox for Auctionator.
    if s.priceSource == nil then s.priceSource = s.useAuctionator and "auctionator" or "none" end
    s.useAuctionator = nil
    -- scannedCosts: ingredients cost what the price source says, not what was paid (off unless ticked)
    -- popupAuction: also open the window for it (off unless ticked)
    return s
end

-- The list's sort key and whether it's descending. The History view has its own: newest first unless changed.
local function Sorting()
    local s = Settings()
    if s.view == "day" then return s.daySort or "item", s.dayDesc ~= false end
    return s.sort, s.desc
end

local function SetSorting(key, desc)
    local s = Settings()
    if s.view == "day" then
        s.daySort, s.dayDesc = key, desc
    else
        s.sort, s.desc = key, desc
    end
end

-- The sorting after a click on a column's header: its first direction, then the other, then the default.
local function NextSorting(key, desc, column, firstDesc, defaultKey, defaultDesc)
    if key ~= column then return column, firstDesc end
    if desc == firstDesc then return column, not firstDesc end
    return defaultKey, defaultDesc
end

-- The selected period, on the ledger and crafting tabs alike.
local function CurrentPeriod()
    return detail and detail.period or Settings().period
end

-- What a row of the History view covers: "today" (a day), "week" or "month".
local function Grouping()
    local period = Settings().period
    return period == "all" and "today" or period
end

-- Whether the ledger tab shows the History view or one of its rows, rather than an item.
local function InHistoryView()
    return tab == "ledger" and Settings().view == "day" and not (detail and detail.auction)
end

-- What the arrows step through: the selected period, or what a row covers in the History view.
local function ShownPeriod()
    return InHistoryView() and Grouping() or CurrentPeriod()
end

-------------------------------------------------------------------------------
-- Data
-------------------------------------------------------------------------------

-- Start of the period, by the local clock: midnight, Monday, the 1st, or 0 for everything.
-- at: a time in the period, instead of now.
local function PeriodStart(period, at)
    if period == "all" then return 0 end
    local t = date("*t", at)
    t.hour, t.min, t.sec, t.isdst = 0, 0, 0, nil
    if period == "week" then
        t.day = t.day - (t.wday + 5) % 7  -- wday: 1 = Sunday
    elseif period == "month" then
        t.day = 1
    end
    return time(t)
end

-- Start of the day, week or month after the one starting at start. It aims half a day past it, safe from DST.
local PERIOD_DAYS = { today = 1.5, week = 7.5, month = 31.5 }
local function NextStart(period, start)
    return PeriodStart(period, start + PERIOD_DAYS[period] * 86400)
end

-- Start and end of the shown day, week or month. The end is nil for the current one and for everything.
local function PeriodRange(period)
    if period == "all" or not viewedAt then return PeriodStart(period) end
    return viewedAt, NextStart(period, viewedAt)
end

-- The name of the day, week or month starting at start.
local function PeriodName(period, start)
    if period == "month" then return date("%B %Y", start) end
    if period == "week" then
        return date("%d %b", start) .. " - " .. date("%d %b", start + 6.5 * 86400)  -- noon, safe from DST
    end
    return date("%a %d %b", start)
end

-- The characters shown: [key] = data, from the character menu. Settings().chars is nil for this character only,
-- "all" for every character on the same auction house (also ones added later), or a set of keys. Never empty: with
-- none of the chosen ones on this auction house, it's this character.
local function ShownCharacters()
    local s = Settings()
    if s.allChars ~= nil then  -- the old All characters checkbox
        if s.allChars then s.chars = "all" end
        s.allChars = nil
    end
    local shown, f = {}, s.chars
    for key, char in pairs(ns.EconomyCharacters()) do
        if f == "all" or (type(f) == "table" and f[key]) or (f == nil and char == ns.char) then shown[key] = char end
    end
    if not next(shown) then shown[ns.charKey] = ns.char end
    return shown
end

local function CountKeys(t)
    local n = 0
    for _ in pairs(t) do n = n + 1 end
    return n
end

-- Whether other characters than this one are shown, so rows and tooltips name whose an entry is.
local function ShowsOthers()
    local shown = ShownCharacters()
    return CountKeys(shown) > 1 or not shown[ns.charKey]
end

-- "Runk Ultra" in its class colour (white for a character not logged in since classes were saved).
local function CharacterName(key, char)
    local name = key:gsub("-", " ", 1)
    local color = char and char.class and C_ClassColor and C_ClassColor.GetClassColor(char.class)
    if color then return color:WrapTextInColorCode(name) end
    local raid = char and char.class and RAID_CLASS_COLORS and RAID_CLASS_COLORS[char.class]
    return raid and raid.colorStr and ("|c" .. raid.colorStr .. name .. "|r") or name
end

-- The race and sex icon of a character (nil before it has logged in with this version, or if the client has none).
-- Retail's atlases are "raceicon-<race>-<sex>"; a few races are named differently from their file name.
local RACE_ATLAS_NAMES = { scourge = { "scourge", "undead" }, undead = { "undead", "scourge" } }
local raceIcons = {}
local function RaceIcon(char)
    if not (char and char.race and char.sex) then return nil end
    local race, sex = char.race:lower(), char.sex == 3 and "female" or "male"
    local id = race .. "-" .. sex
    if raceIcons[id] == nil then
        raceIcons[id] = false
        if C_Texture and C_Texture.GetAtlasInfo then
            for _, name in ipairs(RACE_ATLAS_NAMES[race] or { race }) do
                local atlas = "raceicon-" .. name .. "-" .. sex
                if C_Texture.GetAtlasInfo(atlas) then raceIcons[id] = { atlas = atlas } break end
            end
        end
        local coords = not raceIcons[id] and RACE_ICON_TCOORDS
            and RACE_ICON_TCOORDS[char.race:upper() .. "_" .. sex:upper()]
        if coords then
            raceIcons[id] = { texture = "Interface\Glues\CharacterCreate\UI-CharacterCreate-Races", coords = coords }
        end
        if not raceIcons[id] then ns.Debug("no race icon for " .. id) end
    end
    return raceIcons[id] or nil
end

-- The character menu's button: "All characters", one name, or "3 characters".
local function CharacterFilterText()
    local shown, total = ShownCharacters(), CountKeys(ns.EconomyCharacters())
    local n = CountKeys(shown)
    if n == total and total > 1 then return "All characters" end
    if n == 1 then
        local key, char = next(shown)
        return CharacterName(key, char)
    end
    return n .. " characters"
end

-- Whether anything was recorded before that time.
local function HasEarlier(start)
    for _, char in pairs(ShownCharacters()) do
        for _, list in ipairs({ char.entries or {}, char.crafts or {} }) do
            for _, e in ipairs(list) do
                if e.time and e.time < start then return true end
            end
        end
    end
    return false
end

-- Shows the day, week or month starting at start.
local function ViewPeriod(period, start)
    viewedAt = start < PeriodStart(period) and start or nil
end

-- Scrolls the list to the row of the selected day, week or month, if it's out of sight.
local function ScrollToSelected()
    for i, row in ipairs(rows) do
        if row:IsShown() and row.selected:IsShown() then
            local top, height = (i - 1) * ROW_HEIGHT, scroll:GetHeight()
            local at = scroll:GetVerticalScroll()
            if top < at then
                scroll:SetVerticalScroll(top)
            elseif top + ROW_HEIGHT > at + height then
                scroll:SetVerticalScroll(top + ROW_HEIGHT - height)
            end
            return
        end
    end
end

-- To the previous (-1) or next (1) day, week or month. The History view moves its highlighted row, or the open one.
local function StepPeriod(step)
    local period = ShownPeriod()
    if period == "all" then return end
    local start = PeriodRange(period)
    ViewPeriod(period, step < 0 and PeriodStart(period, start - 1) or NextStart(period, start))
    Refresh()
    if InHistoryView() and not detail then ScrollToSelected() end
end

-- The entries of the characters shown (the character menu; the argument is no longer used). With others than this
-- character shown, owners records whose each entry is.
local function SourceEntries()
    wipe(owners)
    local shown = ShownCharacters()
    if not ShowsOthers() then return ns.char.entries end
    local list = {}
    for key, char in pairs(shown) do
        for _, e in ipairs(char.entries or {}) do
            list[#list + 1] = e
            owners[e] = key
        end
    end
    return list
end

-- What a sale earned: the price minus the auction house cut. The mail's money also returns the
-- listing deposit, which was paid out earlier, so it isn't profit.
local function SaleProceeds(e)
    if e.price then return e.price - (e.cut or 0) end
    return e.net or 0
end

local function NewGroup(key, name)
    return {
        key = key, name = name, sortName = name:lower(), lastTrade = 0, entries = {},
        bought = 0, spent = 0, sold = 0, earned = 0, ahSold = 0, ahEarned = 0, gross = 0, cut = 0, lost = 0,
        listedSold = 0, listed = 0, cancelled = 0, expired = 0,
    }
end

local function AddToGroup(g, e)
    -- Posting, cancelling or expiring is no trade: it doesn't move an item up the list.
    local kind = ns.MoneyKind(e)
    if kind or e.kind == "trade" then g.lastTrade = max(g.lastTrade, e.time or 0) end
    g.entries[#g.entries + 1] = e
    local count = e.count or 1
    if kind == "purchase" then
        if e.kind ~= "repair" then g.bought = g.bought + count end  -- repairs cost money but bring no items
        g.spent = g.spent + (e.price or 0)
    elseif kind == "sale" then
        g.sold = g.sold + count
        g.earned = g.earned + SaleProceeds(e)
        -- Vendor sales stay out of the average sale price and sell-through. Sales to players count in the
        -- average (ahSold is every sale to a player), but not in sell-through, since they weren't listed.
        if e.source ~= "vendor" then
            g.ahSold = g.ahSold + count
            g.ahEarned = g.ahEarned + SaleProceeds(e)
            g.gross = g.gross + (e.price or 0)
            if e.source ~= "trade" then g.listedSold = g.listedSold + count end
        end
        g.cut = g.cut + (e.cut or 0)
    elseif e.kind == "listing" then
        g.listed = g.listed + count
    elseif e.kind == "cancelled" or e.kind == "expired" then
        g[e.kind] = g[e.kind] + count
        g.lost = g.lost + (e.deposit or 0)
    end
end

local itemClasses = {}  -- [itemID] = { class, subclass, className, subclassName }, or false

-- The entry's item class, or nil while its item ID is unknown.
local function ItemClass(e)
    local itemID = e.itemID or ns.ItemIDFromLink(e.link) or ns.ItemIDForName(ns.EntryName(e))
    if not itemID then return end
    local info = itemClasses[itemID]
    if info == nil then
        info = false
        local getInstant = (C_Item and C_Item.GetItemInfoInstant) or GetItemInfoInstant
        if getInstant then
            local ok, _, className, subclassName, _, _, class, subclass = pcall(getInstant, itemID)
            if ok and class then
                info = { class = class, subclass = subclass, className = className, subclassName = subclassName }
            end
        end
        itemClasses[itemID] = info
    end
    return info or nil
end

local function MatchesFilter(e)
    if searchText ~= "" then
        local name = ns.EntryName(e)
        if not (name and name:lower():find(searchText, 1, true)) and not (e.junk and searchText == "junk") then
            return false
        end
    end
    if category and category.special then
        if category.special == "enchant" then return e.enchanted ~= nil end
        return e.goldOnly == true
    elseif category then
        local info = ItemClass(e)
        if not info or info.class ~= category.class then return false end
        if category.subclass and info.subclass ~= category.subclass then return false end
    end
    return true
end

-- The categories of the entries in the period (those without a time always count), as menu options: each class,
-- then its subclasses if it has several.
local function CategoryOptions(entries, since, till)
    local classes, byID = {}, {}
    local enchants, gold = false, false
    for _, e in ipairs(entries) do
        local shown = not e.time or ns.InRange(e.time, since, till)
        enchants = enchants or (shown and e.enchanted ~= nil)
        gold = gold or (shown and e.goldOnly == true)
        local info = shown and ItemClass(e)
        if info then
            local c = byID[info.class]
            if not c then
                c = { class = info.class, text = info.className or "?", subs = {}, seen = {} }
                byID[info.class] = c
                classes[#classes + 1] = c
            end
            if info.subclass and not c.seen[info.subclass] then
                c.seen[info.subclass] = true
                c.subs[#c.subs + 1] = {
                    class = info.class, subclass = info.subclass, text = info.subclassName or "?", indent = true,
                }
            end
        end
    end
    local function byText(a, b) return a.text < b.text end
    table.sort(classes, byText)
    local options = { { text = "All item categories", all = true } }
    for _, c in ipairs(classes) do
        options[#options + 1] = { class = c.class, text = c.text }
        if #c.subs > 1 then
            table.sort(c.subs, byText)
            for _, sub in ipairs(c.subs) do options[#options + 1] = sub end
        end
    end
    -- Traded enchants and gold have no item class of their own.
    if enchants then options[#options + 1] = { special = "enchant", text = "Enchants" } end
    if gold then options[#options + 1] = { special = "gold", text = "Gold" } end
    return options
end

-- The History view's row for a time: a sortable key, a name and when it starts.
local function TimeRow(at)
    local grouping = Grouping()
    local start = PeriodStart(grouping, at)
    return date("%Y-%m-%d", start), PeriodName(grouping, start), start
end

local function BuildGroups(since, till, view)
    local groups, byKey = {}, {}
    local hidden = KindFilter()
    local amountText = OtherAmountText()
    for _, e in ipairs(SourceEntries()) do
        if ns.InRange(e.time, since, till) and not (hidden and hidden(e)) and MatchesFilter(e) then
            local key, name, start
            if view == "day" then
                key, name, start = TimeRow(e.time)
            elseif e.junk then
                -- Grey items sold to a vendor share one row.
                key, name = "junk:", "Junk"
            else
                key = ns.EntryName(e) or "?"
                name = key
            end
            local g = byKey[key]
            if not g then
                g = NewGroup(key, name)
                if view == "day" then g.sortName, g.start = key, start end
                g.junk = e.junk
                g.icon = EntryIcon(e)
                g.mixed = view == "day" or e.junk  -- holds several items
                byKey[key] = g
                groups[#groups + 1] = g
            end
            if not g.mixed then
                g.link = g.link or e.link
                g.itemID = g.itemID or e.itemID or ns.ItemIDFromLink(e.link)
            end
            AddToGroup(g, e)
            if amountText then
                local field = amountText ~= "" and OTHER_KINDS[e.kind] and OTHER_KINDS[e.kind].field
                g.lastTrade = max(g.lastTrade, e.time or 0)
                g.otherCount = (g.otherCount or 0) + (e.count or 1)
                g.otherAmount = (g.otherAmount or 0) + (field and e[field] or 0)
            end
        end
    end
    for _, g in ipairs(groups) do
        g.profit = g.earned - g.spent - g.lost
        table.sort(g.entries, function(a, b) return (a.time or 0) < (b.time or 0) end)
        -- Sales only carry a name: find the ID (learned from links and bags), then the link,
        -- which may only arrive later (GET_ITEM_INFO_RECEIVED refreshes the window).
        if not g.mixed then
            if not g.itemID and g.name ~= "?" then g.itemID = ns.ItemIDForName(g.name) end
            if not g.link and g.itemID then
                local getInfo = (C_Item and C_Item.GetItemInfo) or GetItemInfo
                local ok, _, link = pcall(getInfo, g.itemID)
                if ok and link then g.link = link end
            end
        end
    end
    return groups
end

-- One item's entries, whatever the view and filters, without those hidden(entry) is true for (optional).
-- They match by name, or by item ID unless the item has a suffix ("of the Bear"), since its variants share one ID.
local function ItemGroup(itemID, name, suffixed, since, till, hidden)
    local g = NewGroup(name or "?", name or "?")
    g.itemID = itemID
    for _, e in ipairs(SourceEntries()) do
        if ns.InRange(e.time, since, till) and not (hidden and hidden(e))
            and ((name and ns.EntryName(e) == name) or (not suffixed and e.itemID == itemID)) then
            AddToGroup(g, e)
        end
    end
    g.profit = g.earned - g.spent - g.lost
    table.sort(g.entries, function(a, b) return (a.time or 0) < (b.time or 0) end)
    return g
end

-- The name and link of an auction house item. The auction house knows the name with its suffix.
-- Either can be missing at first; the window refreshes when item info arrives.
local function AuctionItemName(itemKey)
    local name, link = ns.ItemInfo(itemKey.itemID)
    local ok, info = pcall(C_AuctionHouse.GetItemKeyInfo, itemKey)
    if ok and info and info.itemName then
        if info.itemName ~= name then link = nil end  -- suffixed: the plain link names another item
        name = info.itemName
    end
    return name, link
end

local SORTERS = {
    recent = function(g) return g.lastTrade end,
    item = function(g) return g.sortName end,
    bought = function(g) return g.otherCount or g.bought end,
    spent = function(g) return g.otherAmount or g.spent end,
    sold = function(g) return g.sold end,
    earned = function(g) return g.earned end,
    profit = function(g) return g.profit end,
}

local function SortGroups(groups, key, desc)
    local value = SORTERS[key] or SORTERS.recent
    table.sort(groups, function(a, b)
        local va, vb = value(a), value(b)
        if va == vb then return a.sortName < b.sortName end
        if desc then return va > vb end
        return va < vb
    end)
end

-------------------------------------------------------------------------------
-- Formatting
-------------------------------------------------------------------------------

local function SignedMoney(copper)
    -- A loss is red throughout: the minus and the amount (the coin icons keep their colours).
    if copper < 0 then return "|cffff6060-" .. ns.Money(-copper) .. "|r" end
    return ns.Money(copper)
end

local function CountText(count)
    return count == 0 and DASH or format("|cffa0a0a0%d|r", count)
end

local function MoneyText(count, copper)
    return (count == 0 and copper == 0) and DASH or ns.Money(copper)
end

-- Sold share of the auctions that ended: sold / (sold + cancelled + expired).
local function SellThrough(sold, cancelled, expired)
    local ended = sold + cancelled + expired
    if ended == 0 then return end
    return floor(sold / ended * 100 + 0.5)
end

local function Icon(g)
    if g.junk then return JUNK_ICON end
    if g.icon then return g.icon end  -- gold or an enchant traded
    if g.itemID and C_Item and C_Item.GetItemIconByID then
        local ok, icon = pcall(C_Item.GetItemIconByID, g.itemID)
        if ok and icon then return icon end
    end
    return QUESTION_MARK
end

local function EntryAmount(e)
    if ns.MoneyKind(e) == "sale" then return SaleProceeds(e) end
    if e.kind == "expired" or e.kind == "cancelled" then return e.deposit and -e.deposit end
    return e.price
end

local function OwnerName(e)
    local key = owners[e]
    return key and key:match("^[^-]+")
end

-- " vendor", or " to Name"/" from Name" for a trade, in grey, for entries that weren't at the auction house.
local function SourceTag(e)
    if e.kind == "trade" then
        return " |cffa0a0a0" .. (e.out and "to " or "from ") .. (e.player or "?") .. "|r"
    end
    return e.source == "vendor" and " |cffa0a0a0vendor|r" or ""
end

-- The item, for rows that mix items, marked when it was a vendor or a trade.
local function ItemText(e)
    return (e.link or ns.EntryName(e) or "?") .. (SourceTag(e) ~= "" and (" " .. SourceTag(e)) or "")
end

local GREY = 0.65

local function AddStat(label, value)
    GameTooltip:AddDoubleLine(label, value, GREY, GREY, GREY, 1, 1, 1)
end

-- An amount worked out from the craft's ingredients, with how many of those have no price.
local function CostText(copper, craft)
    if craft.unknown == 0 then return ns.Money(copper) end
    local unknown = format("|cffa0a0a0%d unknown|r", craft.unknown)
    return craft.unknown < #craft.parts and (ns.Money(copper) .. " + " .. unknown) or unknown
end

-- Items per craft: measured, "1.49 (150 crafts)", or the recipe's own, "1-3".
local function MakesText(craft)
    if craft.measured then return format("%.2f  |cffa0a0a0(%d crafts)|r", craft.yield, craft.measured) end
    return craft.min == craft.max and tostring(craft.min) or (craft.min .. "-" .. craft.max)
end

-- "This week", or the dates of an earlier one.
local function PeriodLabel(period)
    if viewedAt and period ~= "all" then return PeriodName(period, viewedAt) end
    for _, p in ipairs(PERIODS) do
        if p.key == period then return p.long end
    end
end

-- The crafting cost of one item, "58s 58c" or "4s 36c + 1 unknown", and the margin: the average
-- sale after the cut, vendor sales included (or with scanned prices on, what the item would bring now), minus that
-- cost. No margin without a sale price or with unknown prices.
local function CraftTexts(g, craft, itemID)
    local cost = CostText(craft.unit, craft)
    local sale = ns.UseScannedCosts() and ns.ScannedSale(itemID) or g.sold > 0 and g.earned / g.sold
    local margin = craft.unknown == 0 and sale and SignedMoney(sale - craft.unit) or nil
    return cost, margin
end

-- The crafting cost of the group's item, for the period (the group's own) and for the last CRAFT_DAYS:
-- { { label, craft, cost, margin }, ... }, or nil without a known recipe. Each uses the purchases and
-- sales of its own time.
local function CraftWindows(g, itemID, period)
    if KindFilter() then  -- the margin needs the sales, also when they're filtered out
        local since, till = PeriodRange(period)
        g = ItemGroup(itemID, g.name, true, since, till)
    end
    local craft = ns.CraftCost(itemID, PeriodRange(period))
    if not craft then return end
    local cost, margin = CraftTexts(g, craft, itemID)
    local windows = { { label = PeriodLabel(period), craft = craft, cost = cost, margin = margin } }

    local since = time() - CRAFT_DAYS * 86400
    craft = ns.CraftCost(itemID, since, nil, nil, craft.recipeID)
    cost, margin = CraftTexts(ItemGroup(itemID, g.name, true, since, nil), craft, itemID)
    windows[2] = { label = format("Last %d days", CRAFT_DAYS), craft = craft, cost = cost, margin = margin }
    return windows
end

-- Averages, fees and sell-through for the group, above its entries.
-- Per-unit averages only make sense for one item, so a day or the junk row doesn't show them.
local function AddGroupStats(g)
    local before = GameTooltip:NumLines()
    if not g.mixed and g.bought > 0 then AddStat("Average paid", ns.Money(g.spent / g.bought) .. " each") end
    if not g.mixed and g.ahSold > 0 then AddStat("Average sale price", ns.Money(g.gross / g.ahSold) .. " each") end
    for _, w in ipairs(not g.mixed and CraftWindows(g, g.itemID, CurrentPeriod()) or {}) do
        AddStat("Crafting cost each  |cff808080" .. w.label .. "|r", w.cost)
        if w.margin then AddStat("Margin each, after the cut  |cff808080" .. w.label .. "|r", w.margin) end
    end
    if g.cut > 0 then AddStat("Auction house cut", ns.Money(g.cut)) end
    if g.lost > 0 then AddStat("Deposits lost", ns.Money(g.lost)) end
    local rate = ShowsAuctionEnds() and SellThrough(g.listedSold, g.cancelled, g.expired)
    if rate then
        AddStat("Sell-through", format("%d%%  |cffa0a0a0(%d sold, %d cancelled, %d expired)|r",
            rate, g.listedSold, g.cancelled, g.expired))
    end
    if g.listed > 0 then AddStat("Listed", tostring(g.listed)) end
    if GameTooltip:NumLines() > before then GameTooltip:AddLine(" ") end
end

local function ShowRowTooltip(row)
    local g = row.group
    if not g then return end
    local timeOnly = Settings().view == "day" and Grouping() == "today"
    GameTooltip:SetOwner(row, "ANCHOR_RIGHT")
    GameTooltip:SetText(g.link or g.name)
    AddGroupStats(g)
    local n = #g.entries
    for i = n, max(1, n - TOOLTIP_MAX + 1), -1 do
        local e = g.entries[i]
        local when = date(timeOnly and "%H:%M" or "%m-%d %H:%M", e.time)
        local what = g.mixed and (" " .. ItemText(e)) or SourceTag(e)
        local owner = OwnerName(e)
        local left = format("%s  %s%s%s%s", when, KIND_TEXT[e.kind] or e.kind, what,
            (e.count and e.count > 1) and (" x" .. e.count) or "",
            owner and ("  |cffa0a0a0" .. owner .. "|r") or "")
        local amount = EntryAmount(e)
        local right = amount and SignedMoney(amount) or ""
        if e.kind == "expired" or e.kind == "cancelled" then
            right = amount and ("deposit " .. SignedMoney(amount)) or ""
        elseif e.kind == "disenchant" then
            right = ns.MaterialsText(e.materials)
        elseif e.kind == "listing" and e.deposit then
            right = right .. "  |cffa0a0a0deposit|r " .. ns.Money(e.deposit)
        end
        GameTooltip:AddDoubleLine(left, right, 1, 1, 1, 1, 1, 1)
    end
    if n > TOOLTIP_MAX then
        GameTooltip:AddLine(format("and %d older", n - TOOLTIP_MAX), GREY, GREY, GREY)
    end
    GameTooltip:Show()
end

-------------------------------------------------------------------------------
-- Rows
-------------------------------------------------------------------------------

-- The cells of a row (or a totals row), placed by the given columns.
local function CreateCells(parent, columns)
    local cells = {}
    for c, col in ipairs(columns) do
        local fs = parent:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
        fs:SetJustifyH(col.justify)
        fs:SetWordWrap(false)
        fs:SetHeight(ROW_HEIGHT)
        if col.icon then
            fs:SetPoint("LEFT", col.x + ICON_SIZE + 6, 0)
            fs:SetWidth(col.width - ICON_SIZE - 6)
        else
            fs:SetPoint("LEFT", col.x, 0)
            fs:SetWidth(col.width)
        end
        cells[c] = fs
    end
    return cells
end

-- An empty striped row with a hover highlight.
local function CreateRowFrame(parent, i)
    local row = CreateFrame("Button", nil, parent)
    row:SetHeight(ROW_HEIGHT)
    row:SetPoint("TOPLEFT", 0, -(i - 1) * ROW_HEIGHT)
    row:SetPoint("RIGHT", parent, "RIGHT")

    local stripe = row:CreateTexture(nil, "BACKGROUND")
    stripe:SetAllPoints()
    stripe:SetColorTexture(1, 1, 1, (i % 2 == 0) and 0.04 or 0)

    local highlight = row:CreateTexture(nil, "HIGHLIGHT")
    highlight:SetAllPoints()
    highlight:SetColorTexture(1, 1, 1, 0.1)
    return row
end

local function LinkInChat(link)
    if link then ChatEdit_InsertLink(link) end
end

local function OpenDetail(g)
    detail = { key = g.key, name = g.name, link = g.link, itemID = g.itemID, junk = g.junk, mixed = g.mixed,
        period = g.period, icon = g.icon }
    if g.start then ViewPeriod(Grouping(), g.start) end  -- a History row
    GameTooltip:Hide()
    detailScroll:SetVerticalScroll(0)
    Refresh()
end

-- An item key for an item without a suffix, as the auction house gives them.
local function ItemKey(itemID)
    return { itemID = itemID, itemLevel = 0, itemSuffix = 0, battlePetSpeciesID = 0 }
end

-- Back: to the list, or to the recipe the item was opened from.
local function CloseDetail()
    if detail and detail.from then
        tab = "crafting"
        ShowItem(ItemKey(detail.from), detail.period)
    else
        tab = detail and detail.backTab or tab
        detail = nil
    end
    GameTooltip:Hide()
    Refresh()
end

local function CreateRow(i)
    local row = CreateRowFrame(content, i)
    row.icon = row:CreateTexture(nil, "ARTWORK")
    row.icon:SetSize(ICON_SIZE, ICON_SIZE)
    row.icon:SetPoint("LEFT", 2, 0)
    row.cells = CreateCells(row, COLUMNS)
    -- Marks the History view's selected day, week or month.
    row.selected = row:CreateTexture(nil, "BACKGROUND", nil, 1)
    row.selected:SetAllPoints()
    row.selected:SetColorTexture(1, 0.82, 0, 0.18)
    row.selected:Hide()

    row:SetScript("OnEnter", ShowRowTooltip)
    row:SetScript("OnLeave", GameTooltip_Hide)
    row:SetScript("OnClick", function(self)
        if not self.group then return end
        -- Shift-click links the item in chat, like bag items; ctrl-click opens its recipe, if there is
        -- one; a plain click opens its transactions.
        if IsModifiedClick("CHATLINK") then
            LinkInChat(self.group.link)
        elseif not (IsControlKeyDown() and ns.OpenCraft(self.group.itemID)) then
            OpenDetail(self.group)
        end
    end)
    rows[i] = row
    return row
end

-- What the entry added to the profit (negative: took from it), or nil for a listing or an unknown deposit.
local function ProfitAmount(e)
    local kind = ns.MoneyKind(e)
    if kind == "sale" then return SaleProceeds(e) end
    if kind == "purchase" then return e.price and -e.price end
    if e.kind == "expired" or e.kind == "cancelled" then return e.deposit and -e.deposit end
end

local function PlayerName(e)
    return e.player and e.player ~= "" and e.player or nil
end

local DEPOSIT_TEXT = {
    sale = "Deposit returned",
    listing = "Deposit",
    expired = "Deposit lost",
    cancelled = "Deposit lost",
}

-- One transaction, with exact amounts.
local function ShowEntryTooltip(row)
    local e = row.entry
    if not e then return end
    local count = e.count or 1
    GameTooltip:SetOwner(row, "ANCHOR_RIGHT")
    GameTooltip:SetText(e.link or ns.EntryName(e) or "?")
    GameTooltip:AddDoubleLine((KIND_TEXT[e.kind] or e.kind) .. (count > 1 and (" x" .. count) or ""),
        date("%Y-%m-%d %H:%M", e.time), 1, 1, 1, 1, 1, 1)
    if e.price then
        AddStat(e.kind == "listing" and "Asking price" or "Price", ns.ExactMoney(e.price))
        if count > 1 then AddStat("Each", ns.ExactMoney(e.price / count)) end
    end
    if e.cut then AddStat("Auction house cut", ns.ExactMoney(e.cut)) end
    if e.deposit and DEPOSIT_TEXT[e.kind] then AddStat(DEPOSIT_TEXT[e.kind], ns.ExactMoney(e.deposit)) end
    if e.kind == "disenchant" then AddStat("Materials", ns.MaterialsText(e.materials)) end
    if e.net then AddStat("Received in the mail", ns.ExactMoney(e.net)) end
    if e.source == "vendor" then AddStat("Vendor", e.vendor or "?") end
    if e.source == "trade" then
        AddStat("Traded with", PlayerName(e) or "?")
        AddStat("Direction", e.out and "you gave it" or "you received it")
        if e.enchanted then AddStat("Enchanted", e.enchanted) end
        if e.gold then
            AddStat("Gold", ns.ExactMoney(e.gold))
            AddStat("Items, estimated", ns.ExactMoney(e.price - e.gold))
        end
        if e.split then AddStat("Split", "the trade's share for this item") end
        if not e.price then AddStat("Price", "none: nothing of known value the other way") end
    elseif PlayerName(e) then
        AddStat(e.kind == "purchase" and "Seller" or "Buyer", PlayerName(e))
    end
    if OwnerName(e) then AddStat("Character", OwnerName(e)) end
    GameTooltip:Show()
end

-- From a day's, week's or month's transactions to all those of one of its items, in the Items view.
local function OpenEntryItem(e)
    Settings().view = "item"
    if e.junk then
        OpenDetail({ key = "junk:", name = "Junk", junk = true, mixed = true, period = "all" })
    else
        local name = ns.EntryName(e) or "?"
        OpenDetail({ key = name, name = name, link = e.link, itemID = e.itemID, period = "all", icon = EntryIcon(e) })
    end
end

local function CreateDetailRow(i)
    local row = CreateRowFrame(detailContent, i)
    row.cells = CreateCells(row, DETAIL_COLUMNS)
    row:SetScript("OnEnter", ShowEntryTooltip)
    row:SetScript("OnLeave", GameTooltip_Hide)
    row:SetScript("OnClick", function(self)
        local e = self.entry
        if not e then return end
        if IsModifiedClick("CHATLINK") then
            LinkInChat(e.link)
        elseif IsControlKeyDown() then
            ns.OpenCraft(e.itemID)
        elseif Settings().view == "day" and detail and detail.mixed then
            OpenEntryItem(e)
        end
    end)
    detailRows[i] = row
    return row
end

local function FillDetailRow(row, e, timeOnly, mixed)
    local count = e.count or 1
    local what = PlayerName(e)
    if mixed then
        what = ItemText(e)
    elseif e.source == "vendor" then
        what = (e.vendor or "") .. " |cffa0a0a0(vendor)|r"
    elseif e.source == "trade" then
        what = (e.out and "To " or "From ") .. (PlayerName(e) or "?")
            .. (e.enchanted and ("  |cffa0a0a0on " .. e.enchanted .. "|r") or "")
    elseif e.kind == "disenchant" then
        what = ns.MaterialsText(e.materials)
    end
    local owner = OwnerName(e)
    if owner then what = (what and (what .. "  ") or "") .. "|cffa0a0a0" .. owner .. "|r" end
    local fee = e.kind == "sale" and e.cut or e.kind ~= "sale" and e.deposit or nil
    local amount = ProfitAmount(e)
    local cells = row.cells
    row.entry = e
    cells[1]:SetText(date(timeOnly and "%H:%M" or "%m-%d %H:%M", e.time))
    cells[2]:SetText(KIND_TEXT[e.kind] or e.kind)
    cells[3]:SetText(what or DASH)
    cells[4]:SetText(CountText(count))
    cells[5]:SetText(e.price and ns.Money(e.price / count) or DASH)
    cells[6]:SetText(fee and ns.Money(fee) or DASH)
    cells[7]:SetText(amount and SignedMoney(amount) or DASH)
    row:Show()
end

local function FillCells(cells, g)
    cells[2]:SetText(CountText(g.otherCount or g.bought))
    cells[3]:SetText(g.otherAmount and MoneyText(0, g.otherAmount) or MoneyText(g.bought, g.spent))
    cells[4]:SetText(CountText(g.sold))
    cells[5]:SetText(MoneyText(g.sold, g.earned))
    cells[6]:SetText((g.spent == 0 and g.earned == 0 and g.lost == 0) and DASH or SignedMoney(g.profit))
end

-------------------------------------------------------------------------------
-- Refresh
-------------------------------------------------------------------------------

local TIME_HEADERS = { today = "Day", week = "Week", month = "Month" }

local function UpdateButtons()
    local s = Settings()
    local historyView = InHistoryView()
    local period = ShownPeriod()
    local view = detail and detail.auction and "item" or s.view
    for _, b in ipairs(periodButtons) do
        if b.key == period then b:LockHighlight() else b:UnlockHighlight() end
        if b.key == "all" then b:SetShown(not historyView) end  -- one row for everything is the totals row
    end
    periodNav:SetShown(period ~= "all")
    if periodNav:IsShown() then
        periodNav.label:SetText(PeriodLabel(period))
        periodNav.previous:SetEnabled(HasEarlier((PeriodRange(period))))
        periodNav.next:SetEnabled(viewedAt ~= nil)
    end
    for _, b in ipairs(viewButtons) do
        if b.key == view then b:LockHighlight() else b:UnlockHighlight() end
    end
    charButton.label:SetText(CharacterFilterText())
    craftedCheck:SetChecked(s.craftedOnly and true or false)
    local source = ns.PriceSource() ~= nil
    scannedCheck:SetChecked(source and s.scannedCosts and true or false)
    scannedCheck:SetEnabled(source)
    scannedCheck.label:SetFontObject(source and "GameFontHighlight" or "GameFontDisable")
    categoryButton.label:SetText(category and ("Filter: " .. category.text) or "All item categories")
    categoryButton.clear:SetShown(category ~= nil)
    kindButton.label:SetText(KindFilterText())
    local amountText = OtherAmountText()
    local sort, desc = Sorting()
    for _, h in ipairs(headerButtons) do
        local text = h.text
        if amountText and h.sort == "bought" then text = "Count" end
        if amountText and h.sort == "spent" then text = amountText end
        if h.sort == "item" and s.view == "day" then text = TIME_HEADERS[Grouping()] end
        if h.sort == sort then text = text .. (desc and " |cffffd100v|r" or " |cffffd100^|r") end
        h.label:SetText(text)
    end
end

-- The fees and sell-through line; for one item also its auction house sales and average prices.
local function StatsText(g, averages)
    local parts = {}
    if averages and g.bought > 0 then parts[#parts + 1] = "Average paid " .. ns.Money(g.spent / g.bought) end
    if averages and g.ahSold > 0 then
        -- Before the cut, which follows. Vendor sales aren't in these, so say so when there are any.
        local players = g.sold > g.ahSold and " to players" or ""
        parts[#parts + 1] = format("Sold %d%s for %s", g.ahSold, players, ns.Money(g.gross))
        parts[#parts + 1] = "Average sale" .. players .. " " .. ns.Money(g.gross / g.ahSold)
    end
    parts[#parts + 1] = "Auction house cut " .. ns.Money(g.cut)
    parts[#parts + 1] = "Deposits lost " .. ns.Money(g.lost)
    local rate = ShowsAuctionEnds() and SellThrough(g.listedSold, g.cancelled, g.expired)
    if rate then parts[#parts + 1] = format("Sell-through %d%%", rate) end
    return table.concat(parts, "    ")
end

-- The ingredients behind the crafting cost shown in the transactions screen's bar.
local function ShowCraftTooltip(self)
    if not self.windows then return end
    GameTooltip:SetOwner(self, "ANCHOR_BOTTOMRIGHT")
    GameTooltip:SetText(ns.UseScannedCosts() and format("Crafting cost, by %s's prices", ns.PriceSourceName())
        or "Crafting cost, by average purchase prices")
    for _, w in ipairs(self.windows) do
        GameTooltip:AddLine(" ")
        GameTooltip:AddLine(w.label)
        for _, part in ipairs(w.craft.parts) do
            local name, link = ns.ItemInfo(part.itemID)
            local left = (link or name or ("item " .. part.itemID)) .. (part.count > 1 and (" x" .. part.count) or "")
            local right = part.unit and ns.Money(part.unit * part.count) or "|cffa0a0a0no purchases|r"
            if part.crafted then right = "|cffa0a0a0crafted|r  " .. right end
            if part.later then right = "|cffa0a0a0later price|r  " .. right end
            if part.vendor then right = "|cffa0a0a0vendor price|r  " .. right end
            if part.older then right = "|cffa0a0a0older price|r  " .. right end
            if part.market then right = "|cffa0a0a0" .. ns.PriceSourceName() .. "|r  " .. right end
            GameTooltip:AddDoubleLine(left, right, 1, 1, 1, 1, 1, 1)
        end
        if w.craft.max > 1 or w.craft.measured then
            AddStat("Yield", MakesText(w.craft))
            if w.craft.unknown == 0 then AddStat("Each", ns.Money(w.craft.unit)) end
        end
    end
    GameTooltip:Show()
end

-- Two lines at the right of the bar: the selected period, and the last CRAFT_DAYS.
local function UpdateCraft(group)
    local windows = not detail.mixed
        and CraftWindows(group, detail.itemID, CurrentPeriod()) or nil
    local box = detailBar.craft
    box.windows = windows
    box:SetShown(windows ~= nil)
    -- A long name is cut off where the crafting cost starts.
    local title, room = detailBar.title, CRAFT_TITLE_ROOM
    title:SetWidth(0)
    if windows and title:GetStringWidth() > room then title:SetWidth(room) end
    for i, w in ipairs(windows or {}) do
        local line = box.lines[i]
        line.label:SetText(w.label)
        line.cost:SetText("|cffa0a0a0Crafting cost|r " .. w.cost)
        line.margin:SetText("|cffa0a0a0Margin|r " .. (w.margin or DASH))
    end
end

-- How many of an item the listed transactions add up to: one number for the Count column when they're all of
-- one kind, else a text with what was bought and sold, since adding those up would mean nothing.
local function TotalCounts(group)
    local total, kind, several = 0, nil, false
    for _, e in ipairs(group.entries) do
        several = several or (kind ~= nil and kind ~= e.kind)
        kind = e.kind
        total = total + (e.count or 1)
    end
    if not kind then return end
    if not several then return CountText(total) end
    local parts = {}
    if group.bought > 0 then parts[#parts + 1] = group.bought .. " bought" end
    if group.sold > 0 then parts[#parts + 1] = group.sold .. " sold" end
    return nil, table.concat(parts, ", ")
end

-- The transactions of the clicked item or day, newest first. The group is rebuilt on every refresh,
-- so new entries show up and the period buttons apply.
local function RefreshDetail(group, byDay)
    detail.link = group.link or detail.link
    detail.itemID = group.itemID or detail.itemID

    local filtered = byDay and (searchText ~= "" or category)
    detailBar.icon:SetShown(not byDay)
    detailBar.item:SetShown(not detail.mixed)  -- a day or the junk row is no single item
    if not byDay then detailBar.icon:SetTexture(Icon(detail)) end
    detailBar.title:SetPoint("LEFT", detailBar.back, "RIGHT", byDay and 12 or 40, 0)
    detailBar.title:SetText((detail.link or detail.name)
        .. (filtered and "  |cffa0a0a0(filtered)|r" or ""))
    for c, label in ipairs(detailHeaders) do
        label:SetText(detail.mixed and DETAIL_COLUMNS[c].mixedText or DETAIL_COLUMNS[c].text)
    end

    local n = #group.entries
    for i = 1, n do
        FillDetailRow(detailRows[i] or CreateDetailRow(i), group.entries[n - i + 1],
            byDay and Grouping() == "today", detail.mixed)
    end
    for i = n + 1, #detailRows do
        detailRows[i]:Hide()
        detailRows[i].entry = nil
    end
    detailContent:SetHeight(max(1, n * ROW_HEIGHT))
    emptyText:SetText((filtered or KindFilter()) and "Nothing matches the filter in this period."
        or "Nothing recorded in this period.")
    emptyText:SetShown(n == 0)
    local count, counts = TotalCounts(group)
    detailTotals.cells[3]:SetText(not detail.mixed and counts or "")
    detailTotals.cells[4]:SetText(not detail.mixed and count or "")
    detailTotals.cells[7]:SetText(SignedMoney(group.profit or 0))
    UpdateCraft(group)
    statsLine:SetText(StatsText(group, not detail.mixed))
end

Refresh = function()
    if not (frame and frame:IsShown() and ns.char) then return end
    local s = Settings()
    local since, till = PeriodRange(CurrentPeriod())
    local byDay = s.view == "day"
    local ledger, crafting, options = tab == "ledger", tab == "crafting", tab == "options"
    local disenchanting, trading = tab == "disenchanting", tab == "trades"
    local filters = (ledger and not detail) or (crafting and not ns.CraftingTab.InRecipe())
        or (disenchanting and not ns.DisenchantingTab.InItem()) or (trading and not ns.TradesTab.InTrade())
    for _, part in ipairs(commonParts) do part:SetShown(not options) end
    for _, part in ipairs(viewButtons) do part:SetShown(ledger) end
    kindButton:SetShown(ledger)
    for _, part in ipairs(filterParts) do part:SetShown(filters) end
    -- The arrows follow the last period button shown: the History view has no All.
    local history = InHistoryView()
    local lastPeriod = periodButtons[history and #periodButtons - 1 or #periodButtons]
    periodNav:ClearAllPoints()
    periodNav:SetPoint("LEFT", lastPeriod, "RIGHT", 14, 0)
    for _, part in ipairs(listParts) do part:SetShown(ledger and not detail) end
    for _, part in ipairs(detailParts) do part:SetShown(ledger and detail ~= nil) end
    craftedCheck:SetShown(crafting and filters)
    scannedCheck:SetShown(crafting)
    ns.CraftingTab.SetShown(crafting)
    ns.DisenchantingTab.SetShown(disenchanting)
    ns.TradesTab.SetShown(trading)
    optionsPage:SetShown(options)
    for i, t in ipairs(TABS) do
        if t.key == tab then PanelTemplates_SetTab(frame, i) end
    end
    if options then
        emptyText:Hide()
        statsLine:SetText("")
        categoryMenu:Hide()
        optionsPage.Update()
        return
    end
    UpdateButtons()
    if crafting or disenchanting or trading then
        local empty, stats = (crafting and ns.CraftingTab or disenchanting and ns.DisenchantingTab or ns.TradesTab).Refresh()
        emptyText:SetText(empty or "")
        emptyText:SetShown(empty ~= nil)
        statsLine:SetText(stats or "")
        return
    end
    if detail and detail.auction then
        local key = detail.auction
        local name, link = AuctionItemName(key)
        detail.name, detail.link = name or detail.name, link
        local suffixed = key.itemSuffix ~= nil and key.itemSuffix ~= 0
        RefreshDetail(ItemGroup(key.itemID, name, suffixed, since, till, KindFilter()), false)
        return
    end
    local selected, selectedName  -- the History view's selected row
    if byDay then
        since, till = 0, nil
        selected, selectedName = TimeRow((PeriodRange(Grouping())))
        if detail then detail.key, detail.name = selected, selectedName end  -- the arrows may have moved it
    end
    local groups = BuildGroups(since, till, s.view)
    if detail then
        local group
        for _, g in ipairs(groups) do
            if g.key == detail.key then group = g break end
        end
        RefreshDetail(group or NewGroup(detail.key, detail.name), byDay)
        return
    end
    SortGroups(groups, Sorting())

    local sum = NewGroup("total", "Total")
    for i, g in ipairs(groups) do
        for _, field in ipairs({ "bought", "spent", "sold", "earned", "ahSold", "listedSold", "cut", "lost", "cancelled", "expired" }) do
            sum[field] = sum[field] + g[field]
        end
        if g.otherCount then
            sum.otherCount = (sum.otherCount or 0) + g.otherCount
            sum.otherAmount = (sum.otherAmount or 0) + g.otherAmount
        end
        local row = rows[i] or CreateRow(i)
        row.group = g
        row.selected:SetShown(byDay and g.key == selected)
        row.icon:SetShown(not byDay)
        if not byDay then row.icon:SetTexture(Icon(g)) end
        row.cells[1]:SetText(g.link or g.name)
        FillCells(row.cells, g)
        row:Show()
    end
    for i = #groups + 1, #rows do
        rows[i]:Hide()
        rows[i].group = nil
    end
    content:SetHeight(max(1, #groups * ROW_HEIGHT))
    emptyText:SetText(((searchText ~= "" or category or KindFilter()) and "Nothing matches the filter" or "Nothing recorded")
        .. (byDay and "." or " in this period."))
    emptyText:SetShown(#groups == 0)

    -- Totals row, in the same columns as the rows; profit has deposits lost taken out.
    sum.profit = sum.earned - sum.spent - sum.lost
    totals.cells[1]:SetText("|cffffd100Total|r")
    FillCells(totals.cells, sum)

    statsLine:SetText(StatsText(sum))
end
ns.RefreshWindow = Refresh

-------------------------------------------------------------------------------
-- Frame
-------------------------------------------------------------------------------

local function SavePosition()
    local point, _, relativePoint, x, y = frame:GetPoint()
    Settings().position = { point, relativePoint, x, y }
end

local TOGGLE_WIDTH, TOGGLE_GAP = 60, 2

-- The width of n buttons beside each other.
local function ToggleWidth(n) return n * (TOGGLE_WIDTH + TOGGLE_GAP) - TOGGLE_GAP end

local function CreateToggleButtons(list, buttons, settingKey, anchor, anchorPoint, x, y)
    local prev
    for _, item in ipairs(list) do
        local b = CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
        b:SetSize(TOGGLE_WIDTH, 22)
        if prev then b:SetPoint("LEFT", prev, "RIGHT", TOGGLE_GAP, 0) else b:SetPoint(anchorPoint, anchor, anchorPoint, x, y) end
        b:SetText(item.text)
        b.key = item.key
        b:SetScript("OnClick", function()
            -- Switching views leaves the transactions screen; so does the period in the History view.
            if settingKey == "view" or (Settings().view == "day" and not (detail and detail.auction)) then
                detail = nil
            elseif detail then
                detail.period = nil
            end
            -- A period button always goes to the current day, week or month.
            if settingKey == "period" then viewedAt = nil end
            Settings()[settingKey] = item.key
            Refresh()
        end)
        buttons[#buttons + 1] = b
        if buttons ~= viewButtons then commonParts[#commonParts + 1] = b end
        prev = b
    end
    return prev
end

-- The arrows around the name of the shown day, week or month.
local function CreatePeriodNav()  -- Refresh places it
    periodNav = CreateFrame("Frame", nil, frame)
    periodNav:SetSize(154, 22)
    local function Arrow(text, point, step)
        local b = CreateFrame("Button", nil, periodNav, "UIPanelButtonTemplate")
        b:SetSize(22, 22)
        b:SetPoint(point)
        b:SetText(text)
        b:SetScript("OnClick", function() StepPeriod(step) end)
        return b
    end
    periodNav.previous, periodNav.next = Arrow("<", "LEFT", -1), Arrow(">", "RIGHT", 1)
    periodNav.label = periodNav:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    periodNav.label:SetPoint("LEFT", 22, 0)
    periodNav.label:SetPoint("RIGHT", -22, 0)
    periodNav.label:SetWordWrap(false)
    commonParts[#commonParts + 1] = periodNav
end

-- A labelled checkbox; clicking the label works too. The caller places it and sets its state.
local function CreateCheck(parent, text, onClick)
    local check = CreateFrame("CheckButton", nil, parent, "UICheckButtonTemplate")
    check:SetSize(24, 24)
    check.label = check:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    check.label:SetPoint("LEFT", check, "RIGHT", 2, 0)
    check.label:SetText(text)
    check:SetHitRectInsets(0, -(check.label:GetStringWidth() + 4), 0, 0)
    check:SetScript("OnClick", function(self)
        onClick(self:GetChecked() and true or false)
        Refresh()
    end)
    return check
end

local function FilterChanged()
    scroll:SetVerticalScroll(0)
    ns.CraftingTab.ScrollToTop()
    ns.DisenchantingTab.ScrollToTop()
    ns.TradesTab.ScrollToTop()
    detailScroll:SetVerticalScroll(0)
    Refresh()
end

-- The menu of the category and event filters. Its parent is a screen-wide button, so a click anywhere else closes it.
local MENU_ROW, MENU_WIDTH, MENU_SEPARATOR = 18, 190, 7
local KIND_WIDTH = 106  -- the event filter's button
local CHAR_WIDTH = 120  -- the character menu's button

-- Grey fill (0-1) with the tooltip's rounded border. The frame needs BackdropTemplate.
local function SetRoundedBackdrop(f, grey)
    f:SetBackdrop({
        bgFile = "Interface\\Buttons\\WHITE8x8",
        edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
        edgeSize = 12,
        insets = { left = 3, right = 3, top = 3, bottom = 3 },
    })
    f:SetBackdropColor(grey, grey, grey, 1)
    f:SetBackdropBorderColor(0.6, 0.6, 0.6, 1)
end

local function CreateCategoryMenu()
    local closer = CreateFrame("Button", nil, frame)
    closer:SetAllPoints(UIParent)
    closer:SetFrameStrata("DIALOG")
    closer:RegisterForClicks("AnyUp")
    closer:SetScript("OnClick", closer.Hide)
    closer:Hide()

    local menu = CreateFrame("Frame", nil, closer, "BackdropTemplate")
    menu:SetFrameLevel(closer:GetFrameLevel() + 5)
    menu:SetClampedToScreen(true)
    menu:EnableMouse(true)
    SetRoundedBackdrop(menu, 0.05)

    closer.menu, closer.buttons = menu, {}
    return closer
end

-- Marks the selected options: ticks in a menu of toggles, else a gold text.
local function MarkMenu()
    local toggles, isSelected = categoryMenu.toggles, categoryMenu.isSelected
    for _, b in ipairs(categoryMenu.buttons) do
        if b:IsShown() then
            local selected = isSelected(b.option) and true or false
            local header = b.option.header
            b.box:SetShown(toggles and not header)
            b.tick:SetShown(toggles and selected and not header)
            b.label:SetText((header or selected and not toggles) and ("|cffffd100" .. b.option.text .. "|r") or b.option.text)
        end
    end
end

-- Opens the menu under the button. options: { text, indent, header, icon = { atlas | texture, coords }, separator
-- (a line under it) }; isSelected(option) marks the current one, and
-- pick(option) is called with the one clicked. toggles: the options have checkboxes, and clicking one leaves
-- the menu open.
local function ShowMenu(button, width, options, isSelected, pick, toggles)
    local menu, buttons = categoryMenu.menu, categoryMenu.buttons
    categoryMenu.pick, categoryMenu.isSelected, categoryMenu.toggles = pick, isSelected, toggles or false
    menu:ClearAllPoints()
    menu:SetPoint("TOPLEFT", button, "BOTTOMLEFT", 0, -2)
    local y = 4
    for i, option in ipairs(options) do
        local b = buttons[i]
        if not b then
            b = CreateFrame("Button", nil, menu)
            b.icon = b:CreateTexture(nil, "ARTWORK")
            b.icon:SetSize(16, 16)
            b.line = b:CreateTexture(nil, "ARTWORK")
            b.line:SetHeight(1)
            b.line:SetPoint("TOPLEFT", b, "BOTTOMLEFT", 2, -MENU_SEPARATOR / 2)
            b.line:SetPoint("TOPRIGHT", b, "BOTTOMRIGHT", -2, -MENU_SEPARATOR / 2)
            b.line:SetColorTexture(1, 1, 1, 0.25)
            local highlight = b:CreateTexture(nil, "HIGHLIGHT")
            highlight:SetAllPoints()
            highlight:SetColorTexture(1, 1, 1, 0.15)
            b.label = b:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
            b.label:SetJustifyH("LEFT")
            b.label:SetWordWrap(false)
            b.box = b:CreateTexture(nil, "ARTWORK")
            b.box:SetSize(18, 18)
            b.box:SetPoint("LEFT", 2, 0)
            b.box:SetTexture("Interface\\Buttons\\UI-CheckBox-Up")
            b.tick = b:CreateTexture(nil, "OVERLAY")
            b.tick:SetAllPoints(b.box)
            b.tick:SetTexture("Interface\\Buttons\\UI-CheckBox-Check")
            b:SetScript("OnClick", function(self)
                categoryMenu.pick(self.option)
                if categoryMenu.toggles then MarkMenu() else categoryMenu:Hide() end
                FilterChanged()
            end)
            buttons[i] = b
        end
        b:ClearAllPoints()
        b:SetPoint("TOPLEFT", 4, -y)
        y = y + MENU_ROW + (option.separator and MENU_SEPARATOR or 0)
        b:SetSize(width - 8, MENU_ROW)
        b.option = option
        b:SetEnabled(not option.header)
        b.line:SetShown(option.separator and true or false)
        local left = toggles and not option.header and 24 or option.indent and 18 or 4
        local icon = option.icon
        b.icon:SetShown(icon and true or false)
        if icon then
            b.icon:ClearAllPoints()
            b.icon:SetPoint("LEFT", left, 0)
            if icon.atlas then
                b.icon:SetAtlas(icon.atlas)
            else
                b.icon:SetTexture(icon.texture)
                if icon.coords then b.icon:SetTexCoord(unpack(icon.coords)) else b.icon:SetTexCoord(0, 1, 0, 1) end
            end
            left = left + 20
        end
        b.label:ClearAllPoints()
        b.label:SetPoint("LEFT", left, 0)
        b.label:SetPoint("RIGHT", -4, 0)
        b:Show()
    end
    for i = #options + 1, #buttons do buttons[i]:Hide() end
    menu:SetSize(width, y + 4)
    MarkMenu()
    categoryMenu:Show()
end

local function ShowCategoryMenu()
    local s = Settings()
    local entries = tab == "crafting" and ns.CraftingTab.Items()
        or tab == "disenchanting" and ns.DisenchantingTab.Items()
        or tab == "trades" and ns.TradesTab.Items() or SourceEntries()
    local since, till = PeriodRange(InHistoryView() and "all" or CurrentPeriod())
    local options = CategoryOptions(entries, since, till)
    ShowMenu(categoryButton, MENU_WIDTH, options, function(option)
        if not category then return option.all end
        return option.class == category.class and option.subclass == category.subclass
            and option.special == category.special
    end, function(option) category = not option.all and option or nil end)
end

local function ShowCharacterMenu()
    local all = ns.EconomyCharacters()
    local options = { { text = "All characters", all = true, separator = true } }
    for key, char in pairs(all) do
        options[#options + 1] = { key = key, text = CharacterName(key, char), sortName = key:lower(),
            current = key == ns.charKey, icon = RaceIcon(char) }
    end
    -- This character first, then by name.
    table.sort(options, function(a, b)
        if a.all or b.all then return a.all and not b.all end
        if a.current ~= b.current then return a.current end
        return a.sortName < b.sortName
    end)
    local total = #options - 1
    ShowMenu(charButton, 190, options, function(option)
        local shown = ShownCharacters()
        if option.all then return CountKeys(shown) == total end
        return shown[option.key] ~= nil
    end, function(option)
        local s, shown = Settings(), ShownCharacters()
        if option.all then  -- every character, or back to this one alone
            if CountKeys(shown) == total then s.chars = nil else s.chars = "all" end
            return
        end
        local set = {}
        for key in pairs(shown) do set[key] = true end
        set[option.key] = not set[option.key] or nil
        local n = CountKeys(set)
        if n == 0 or (n == 1 and set[ns.charKey]) then
            s.chars = nil
        elseif n == total then
            s.chars = "all"
        else
            s.chars = set
        end
    end, true)
end

local function ShowKindMenu()
    ShowMenu(kindButton, 118, KIND_OPTIONS, function(option)
        if option.header then return false end
        if option.source then return not hiddenSources[option.source] end
        if not option.kind then return not next(hiddenKinds) end
        return not hiddenKinds[option.kind]
    end, function(option)
        if option.source then
            hiddenSources[option.source] = not hiddenSources[option.source] or nil
        elseif option.kind then
            hiddenKinds[option.kind] = not hiddenKinds[option.kind] or nil
        elseif next(hiddenKinds) then
            wipe(hiddenKinds)
        else
            for _, o in ipairs(KIND_OPTIONS) do
                if o.kind then hiddenKinds[o.kind] = true end
            end
        end
    end, true)
end

-- A flat grey button that opens a menu. Its label leaves room at the right. parent: the window by default.
local function CreateMenuButton(width, room, onClick, parent)
    local button = CreateFrame("Button", nil, parent or frame, "BackdropTemplate")
    button:SetSize(width, 24)
    SetRoundedBackdrop(button, 0.2)
    button:SetScript("OnEnter", function(self) self:SetBackdropColor(0.3, 0.3, 0.3, 1) end)
    button:SetScript("OnLeave", function(self) self:SetBackdropColor(0.2, 0.2, 0.2, 1) end)
    button:SetScript("OnClick", onClick)
    button.label = button:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    button.label:SetPoint("LEFT", 8, 0)
    button.label:SetPoint("RIGHT", -room, 0)
    button.label:SetJustifyH("LEFT")
    button.label:SetWordWrap(false)
    return button
end

local function CreateScrollList(headerY, parent)
    local list = CreateFrame("ScrollFrame", nil, parent or frame, "UIPanelScrollFrameTemplate")
    list:SetPoint("TOPLEFT", 12, headerY - 22)
    list:SetPoint("BOTTOMRIGHT", -32, 60)
    local child = CreateFrame("Frame", nil, list)
    child:SetSize(WIDTH - 46, 1)
    list:SetScrollChild(child)
    return list, child
end

-- A totals row under a divider: same width and column positions as the rows above it.
local function CreateTotals(columns, parent)
    local row = CreateFrame("Frame", nil, parent or frame)
    row:SetPoint("BOTTOMLEFT", 12, 32)
    row:SetSize(WIDTH - 46, ROW_HEIGHT)
    local divider = row:CreateTexture(nil, "ARTWORK")
    divider:SetColorTexture(1, 1, 1, 0.2)
    divider:SetHeight(1)
    divider:SetPoint("BOTTOMLEFT", row, "TOPLEFT", 0, 2)
    divider:SetPoint("BOTTOMRIGHT", row, "TOPRIGHT", 0, 2)
    row.cells = CreateCells(row, columns)
    return row
end

local function CreateFilters(x, y)
    local search = CreateFrame("EditBox", "BigLedgerSearchBox", frame, "SearchBoxTemplate")
    search:SetSize(220, 22)
    search:SetPoint("TOPLEFT", x, y)
    search:SetAutoFocus(false)
    search:HookScript("OnTextChanged", function(self)
        local text = strtrim(self:GetText() or ""):lower()
        if text == searchText then return end
        searchText = text
        FilterChanged()
    end)

    -- A flat grey button: "All item categories", or "Filter: <category>" with an x that clears it.
    categoryButton = CreateMenuButton(MENU_WIDTH, 24, ShowCategoryMenu)
    categoryButton:SetPoint("LEFT", search, "RIGHT", 10, 0)

    local clear = CreateFrame("Button", nil, categoryButton)
    clear:SetSize(18, 18)
    clear:SetPoint("RIGHT", -3, 0)
    local cross = clear:CreateTexture(nil, "ARTWORK")
    cross:SetAllPoints()
    cross:SetTexture("Interface\\FriendsFrame\\ClearBroadcastIcon")
    cross:SetAlpha(0.6)
    clear:SetScript("OnEnter", function() cross:SetAlpha(1) end)
    clear:SetScript("OnLeave", function() cross:SetAlpha(0.6) end)
    clear:SetScript("OnClick", function()
        category = nil
        FilterChanged()
    end)
    clear:Hide()
    categoryButton.clear = clear

    categoryMenu = CreateCategoryMenu()

    -- The event filter, in the same place on the transactions screen.
    kindButton = CreateMenuButton(KIND_WIDTH, 6, ShowKindMenu)
    kindButton:SetPoint("TOPRIGHT", -14, y + 1)

    filterParts[#filterParts + 1] = search
    filterParts[#filterParts + 1] = categoryButton
end

-- A button over an item's icon and name in a bar: hovering shows the item's own tooltip, and shift- and
-- ctrl-click work as on the rows. getItem returns the item ID and link, either may be nil.
local function CreateItemButton(bar, icon, title, getItem)
    local button = CreateFrame("Button", nil, bar)
    button:SetHeight(24)
    button:SetPoint("LEFT", icon, "LEFT")
    button:SetPoint("RIGHT", title, "RIGHT")
    button:SetScript("OnEnter", function(self)
        local itemID, link = getItem()
        if not (itemID or link) then return end
        GameTooltip:SetOwner(self, "ANCHOR_BOTTOMLEFT", 24, 0)
        if link then GameTooltip:SetHyperlink(link) else GameTooltip:SetItemByID(itemID) end
        GameTooltip:Show()
    end)
    button:SetScript("OnLeave", GameTooltip_Hide)
    button:SetScript("OnClick", function()
        local itemID, link = getItem()
        if IsModifiedClick("CHATLINK") then
            LinkInChat(link or select(2, ns.ItemInfo(itemID)))
        elseif IsControlKeyDown() then
            ns.OpenCraft(itemID)
        end
    end)
    return button
end

-- The transactions screen: a bar with Back and the item (in place of the filters), its own headers,
-- list and totals row. The list keeps its scroll position while this is open.
local function CreateDetail(barX, barY, headerY)
    detailBar = CreateFrame("Frame", nil, frame)
    detailBar:SetPoint("TOPLEFT", barX, barY)
    detailBar:SetSize(WIDTH - 12 - barX, 24)
    local back = CreateFrame("Button", nil, detailBar, "UIPanelButtonTemplate")
    back:SetSize(72, 22)
    back:SetPoint("LEFT")
    back:SetText("Back")
    back:SetScript("OnClick", CloseDetail)
    detailBar.back = back
    detailBar.icon = detailBar:CreateTexture(nil, "ARTWORK")
    detailBar.icon:SetSize(22, 22)
    detailBar.icon:SetPoint("LEFT", back, "RIGHT", 12, 0)
    detailBar.title = detailBar:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    detailBar.title:SetJustifyH("LEFT")
    detailBar.title:SetWordWrap(false)

    detailBar.item = CreateItemButton(detailBar, detailBar.icon, detailBar.title, function()
        if detail then return detail.itemID, detail.link end
    end)

    -- Crafting cost and margin at the right end; hovering lists the ingredients.
    local craftBox = CreateFrame("Frame", nil, detailBar)
    craftBox:SetSize(340, 26)
    craftBox:SetPoint("RIGHT", -(KIND_WIDTH + 12), 0)  -- beside the event filter
    craftBox:EnableMouse(true)
    craftBox.lines = {}
    for i = 1, 2 do
        local line = {}
        for _, cell in ipairs({ { "margin", 0, 95 }, { "cost", -100, 150 }, { "label", -255, 85 } }) do
            local fs = craftBox:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
            fs:SetPoint("RIGHT", cell[2], i == 1 and 7 or -7)
            fs:SetWidth(cell[3])
            fs:SetJustifyH("RIGHT")
            fs:SetWordWrap(false)
            line[cell[1]] = fs
        end
        line.label:SetTextColor(GREY, GREY, GREY)
        craftBox.lines[i] = line
    end
    craftBox:SetScript("OnEnter", ShowCraftTooltip)
    craftBox:SetScript("OnLeave", GameTooltip_Hide)
    craftBox:Hide()
    detailBar.craft = craftBox

    local headers = CreateFrame("Frame", nil, frame)
    headers:SetPoint("TOPLEFT", 12, headerY)
    headers:SetSize(WIDTH - 46, 18)
    for c, col in ipairs(DETAIL_COLUMNS) do
        local label = headers:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        label:SetPoint("LEFT", col.x, 0)
        label:SetWidth(col.width)
        label:SetJustifyH(col.justify)
        label:SetWordWrap(false)
        detailHeaders[c] = label
    end

    detailScroll, detailContent = CreateScrollList(headerY)
    detailTotals = CreateTotals(DETAIL_COLUMNS)
    detailTotals.cells[1]:SetText("|cffffd100Total|r")

    for _, part in ipairs({ detailBar, headers, detailScroll, detailTotals }) do
        detailParts[#detailParts + 1] = part
    end
end

-- The modern window frame with the addon's icon as its round portrait, and the auction house's own grey artwork behind
-- the list (a flat grey if the client doesn't have it).
local LIST_ATLAS = "auctionhouse-background-index"

local function StyleWindow(listTop)
    if frame.SetPortraitTextureRaw then
        frame:SetPortraitTextureRaw(ns.ICON)  -- already round
    elseif frame.SetPortraitToAsset then
        frame:SetPortraitToAsset(ns.ICON)
    elseif ButtonFrameTemplate_HidePortrait then
        ButtonFrameTemplate_HidePortrait(frame)
    end
    if ButtonFrameTemplate_HideButtonBar then ButtonFrameTemplate_HideButtonBar(frame) end
    if frame.SetTitle then frame:SetTitle("BigLedger") end

    local inset = frame.Inset or frame
    if frame.Inset then
        inset:ClearAllPoints()
        inset:SetPoint("TOPLEFT", 8, listTop)
        inset:SetPoint("BOTTOMRIGHT", -6, 6)
        if inset.Bg then inset.Bg:Hide() end
    end
    local background = inset:CreateTexture(nil, "BACKGROUND", nil, 1)
    background:SetPoint("TOPLEFT", frame, "TOPLEFT", 10, listTop - 2)
    background:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -8, 8)
    if C_Texture and C_Texture.GetAtlasInfo and C_Texture.GetAtlasInfo(LIST_ATLAS) then
        background:SetAtlas(LIST_ATLAS)
    else
        background:SetColorTexture(0.16, 0.16, 0.16, 1)
    end
end

-- The options tab. needs: another option's key that must be on for this one to matter. choices: makes it a
-- dropdown of { key, text, available }, where get and set use the key; one that isn't available is greyed out.
local OPTIONS = {
    { header = "Auction house" },
    { key = "follow", text = "Show the item open at the auction house",
        get = function() return Settings().followAuction end,
        set = function(on) Settings().followAuction = on end },
    { key = "popup", text = "Open the window automatically", needs = "follow",
        get = function() return Settings().popupAuction end,
        set = function(on) Settings().popupAuction = on end },
    { header = "Prices" },
    { key = "source", text = "Estimated prices from", choices = function() return ns.PRICE_SOURCES end,
        get = function() return Settings().priceSource end,
        set = function(key) Settings().priceSource = key end },
    { header = "Minimap" },
    { key = "minimap", text = "Show the minimap icon",
        get = function() return ns.IsMinimapButtonShown() end,
        set = function(on) ns.SetMinimapButtonShown(on) end },
}

local function CreateDropdown(parent, option)
    local dropdown = CreateFrame("DropdownButton", nil, parent, "WowStyle1DropdownTemplate")
    dropdown:SetWidth(180)
    dropdown:SetupMenu(function(_, root)
        for _, choice in ipairs(option.choices()) do
            local available = not choice.available or choice.available()
            local radio = root:CreateRadio(choice.text .. (available and "" or " (not loaded)"),
                function(key) return option.get() == key end,
                function(key)
                    option.set(key)
                    Refresh()
                end, choice.key)
            radio:SetEnabled(available)
        end
    end)
    return dropdown
end

local function CreateOptions(top)
    optionsPage = CreateFrame("Frame", nil, frame)
    optionsPage:SetPoint("TOPLEFT", 12, -26)
    optionsPage:SetPoint("BOTTOMRIGHT", -8, 8)
    local title = optionsPage:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    title:SetPoint("TOPLEFT", PORTRAIT_WIDTH - 8, -14)
    title:SetText("Options")

    local checks = {}
    local y = top + 26 - 12
    for i, option in ipairs(OPTIONS) do
        if option.header then
            if i > 1 then y = y - 12 end
            local header = optionsPage:CreateFontString(nil, "OVERLAY", "GameFontNormal")
            header:SetPoint("TOPLEFT", 12, y)
            header:SetText(option.header)
            y = y - 20
        elseif option.choices then
            local label = optionsPage:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
            label:SetPoint("TOPLEFT", 14, y - 8)
            label:SetText(option.text)
            CreateDropdown(optionsPage, option):SetPoint("LEFT", label, "RIGHT", 10, 0)
            y = y - 32
        else
            local check = CreateCheck(optionsPage, option.text, option.set)
            check:SetPoint("TOPLEFT", option.needs and 34 or 10, y)
            checks[option.key] = check
            y = y - 26
        end
    end

    function optionsPage.Update()
        for _, option in ipairs(OPTIONS) do
            local check = checks[option.key]
            if check then
                local enabled = not option.needs or checks[option.needs]:GetChecked()
                check:SetChecked(option.get() and true or false)
                check:SetEnabled(enabled and true or false)
                check.label:SetFontObject(enabled and "GameFontHighlight" or "GameFontDisable")
            end
        end
    end
end

-- The ledger and crafting tabs show the same item: detail decides, and the crafting tab follows with the
-- item's recipe. Without one it shows the recipe the item is an ingredient of, if it was opened from
-- there, or else its list.
local function SyncCrafting()
    if tab ~= "crafting" then return end
    if detail and not detail.mixed then
        ns.CraftingTab.ShowItem(detail.itemID, detail.from)
    else
        ns.CraftingTab.ShowItem(nil)
    end
end

-- The tabs under the window. PanelTemplates_SetTab finds them by name.
local function CreateTabs()
    local prev
    for i, info in ipairs(TABS) do
        local b = CreateFrame("Button", "BigLedgerFrameTab" .. i, frame, "PanelTabButtonTemplate")
        b:SetID(i)
        b:SetText(info.text)
        if prev then b:SetPoint("LEFT", prev, "RIGHT", 3, 0) else b:SetPoint("TOPLEFT", frame, "BOTTOMLEFT", 11, 2) end
        b:SetScript("OnClick", function()
            tab = info.key
            SyncCrafting()
            Refresh()
        end)
        PanelTemplates_TabResize(b, 0)
        prev = b
    end
    PanelTemplates_SetNumTabs(frame, #TABS)
    frame:SetClampRectInsets(0, 0, 0, -30)  -- keeps the tabs on the screen too
end

local function AuctionKey(itemKey)
    return itemKey.itemID .. ":" .. (itemKey.itemSuffix or 0)
end

-- Points both tabs at an item, without refreshing. period is optional.
ShowItem = function(itemKey, period)
    detail = { key = AuctionKey(itemKey), name = "...", itemID = itemKey.itemID, auction = itemKey, period = period }
    detailScroll:SetVerticalScroll(0)
    SyncCrafting()
end

-- The crafting tab opened an item's recipe, or closed it (nil).
local function OnCraftingItem(itemID)
    if not itemID then
        detail = nil
    elseif not (detail and not detail.mixed and detail.itemID == itemID) then
        ShowItem(ItemKey(itemID), detail and detail.period)
    end
end

-- An ingredient was clicked on the recipe page of the item from, or a material on backTab: shows its
-- transactions.
local function OpenIngredient(itemID, from, backTab)
    tab = "ledger"
    ShowItem(ItemKey(itemID), detail and detail.period)
    detail.from, detail.backTab = from, backTab
    GameTooltip:Hide()
    Refresh()
end

local function CreateWindow()
    frame = CreateFrame("Frame", "BigLedgerFrame", UIParent, "ButtonFrameTemplate")
    frame:SetSize(WIDTH, HEIGHT)
    frame:SetFrameStrata("HIGH")
    frame:SetClampedToScreen(true)
    frame:SetMovable(true)
    frame:EnableMouse(true)
    frame:RegisterForDrag("LeftButton")
    frame:SetScript("OnDragStart", frame.StartMoving)
    frame:SetScript("OnDragStop", function(self)
        self:StopMovingOrSizing()
        SavePosition()
    end)
    local pos = Settings().position
    if pos then
        frame:SetPoint(pos[1], UIParent, pos[2], pos[3], pos[4])
    else
        frame:SetPoint("CENTER")
    end
    tinsert(UISpecialFrames, "BigLedgerFrame")  -- Escape closes it

    CreateToggleButtons(PERIODS, periodButtons, "period", frame, "TOPLEFT", PORTRAIT_WIDTH, TOP_Y)
    CreatePeriodNav()
    CreateToggleButtons(VIEWS, viewButtons, "view", frame, "TOPLEFT", WIDTH - 14 - ToggleWidth(#VIEWS), TOP_Y)

    -- The character menu, at the left of the second row on every screen; the search or an item's bar starts after it.
    charButton = CreateMenuButton(CHAR_WIDTH, 6, ShowCharacterMenu)
    commonParts[#commonParts + 1] = charButton
    charButton:SetPoint("TOPLEFT", 12, BAR_Y + 1)
    local barX = 12 + CHAR_WIDTH + 12
    -- On the crafting tab, also on a recipe page. Greyed out without a price source.
    scannedCheck = CreateCheck(frame, "Use estimates", function(on) Settings().scannedCosts = on end)
    scannedCheck:SetPoint("TOPRIGHT", -(scannedCheck.label:GetStringWidth() + 18), TOP_Y + 1)
    -- Only on the crafting tab's list, under the other one.
    craftedCheck = CreateCheck(frame, "Crafted only", function(on)
        Settings().craftedOnly = on
        ns.CraftingTab.ScrollToTop()
    end)

    CreateFilters(barX, BAR_Y)
    craftedCheck:SetPoint("TOPLEFT", scannedCheck, "TOPLEFT", 0, BAR_Y - TOP_Y)

    -- Column headers; clicking one sorts by it, clicking again reverses.
    local headerY = HEADER_Y
    StyleWindow(headerY + 4)
    for _, col in ipairs(COLUMNS) do
        local h = CreateFrame("Button", nil, frame)
        h:SetSize(col.width, 18)
        h:SetPoint("TOPLEFT", 14 + col.x, headerY)
        h.label = h:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        h.label:SetAllPoints()
        h.label:SetJustifyH(col.justify)
        h.text, h.sort = col.text, col.sort
        h:SetScript("OnClick", function()
            local sort, desc = Sorting()
            local history = Settings().view == "day"
            -- Biggest or newest first, but item names from A. By default the latest trade or date is on top.
            SetSorting(NextSorting(sort, desc, col.sort, col.sort ~= "item" or history,
                history and "item" or "recent", true))
            Refresh()
        end)
        headerButtons[#headerButtons + 1] = h
        listParts[#listParts + 1] = h
    end

    scroll, content = CreateScrollList(headerY)

    emptyText = frame:CreateFontString(nil, "OVERLAY", "GameFontDisable")
    emptyText:SetPoint("CENTER", scroll, "CENTER")
    emptyText:SetText("Nothing recorded in this period.")

    totals = CreateTotals(COLUMNS)
    listParts[#listParts + 1] = scroll
    listParts[#listParts + 1] = totals
    CreateDetail(barX, BAR_Y + 1, headerY)

    -- Fees and sell-through for the period.
    statsLine = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    statsLine:SetPoint("BOTTOMLEFT", 12 + ICON_SIZE + 6, 14)
    statsLine:SetTextColor(GREY, GREY, GREY)
    statsLine:SetJustifyH("LEFT")

    ns.CraftingTab.Create(frame, barX, BAR_Y + 1, headerY, categoryButton)
    ns.DisenchantingTab.Create(frame, barX, BAR_Y + 1, headerY)
    ns.TradesTab.Create(frame, barX, BAR_Y + 1, headerY)
    CreateOptions(headerY)
    CreateTabs()

    frame:SetScript("OnShow", function()
        if auctionItem and Settings().followAuction then ShowItem(auctionItem) end
        Refresh()
    end)
    frame:SetScript("OnHide", function()
        categoryMenu:Hide()
        -- The window always opens on the list, or on the item open at the auction house.
        detail, viewedAt = nil, nil
        ns.CraftingTab.Reset()
        ns.DisenchantingTab.Reset()
        ns.TradesTab.Reset()
        tab = "ledger"
        openedByAuction = false
    end)
    frame:Hide()
end

-- Shared with CraftingTab.lua, DisenchantingTab.lua and TradesTab.lua.
ns.ui = {
    WIDTH = WIDTH, ROW_HEIGHT = ROW_HEIGHT, ICON_SIZE = ICON_SIZE, DASH = DASH, CRAFT_DAYS = CRAFT_DAYS,
    Settings = Settings, NextSorting = NextSorting, CurrentPeriod = CurrentPeriod,
    OnCraftingItem = OnCraftingItem, OpenIngredient = OpenIngredient,
    PeriodRange = PeriodRange, PeriodLabel = PeriodLabel,
    SourceEntries = SourceEntries, MatchesFilter = MatchesFilter,
    ShownCharacters = ShownCharacters, ShowsOthers = ShowsOthers, OwnerName = OwnerName,
    SearchText = function() return searchText end, HasCategory = function() return category ~= nil end, NewGroup = NewGroup, AddToGroup = AddToGroup,
    SellThrough = SellThrough, CraftWindows = CraftWindows,
    Icon = Icon, SignedMoney = SignedMoney, CountText = CountText, CostText = CostText, MakesText = MakesText, StatsText = StatsText,
    ShowCraftTooltip = ShowCraftTooltip, LinkInChat = LinkInChat,
    CreateCells = CreateCells, CreateRowFrame = CreateRowFrame, CreateScrollList = CreateScrollList,
    CreateTotals = CreateTotals, CreateItemButton = CreateItemButton,
    CreateMenuButton = CreateMenuButton, ShowMenu = ShowMenu,
}

function ns.ToggleWindow()
    if not frame then CreateWindow() end
    frame:SetShown(not frame:IsShown())
end

-------------------------------------------------------------------------------
-- Following the auction house
-------------------------------------------------------------------------------

-- Opening or refreshing an item, in Blizzard's window or Auctionator's, or putting one up for sale asks
-- the server for its listings. An open window shows that item's transactions, every time. A closed one
-- shows them when it's opened, or pops up with them if that option is on.
local function OnAuctionItem(itemKey)
    if type(itemKey) ~= "table" or not itemKey.itemID or not ns.char then return end
    if not Settings().followAuction then return end
    -- Auctionator's undercut scan on its Cancelling tab searches every listed item in turn.
    if AuctionatorCancellingFrame and AuctionatorCancellingFrame:IsVisible() then return end
    local id = AuctionKey(itemKey)
    local shown = frame and frame:IsShown()
    ns.Debug("auction item opened", id, "window shown", shown)
    auctionItem = itemKey
    if shown then
        -- Already there: keep its period and scroll position.
        if not (detail and detail.auction and detail.key == id) then
            GameTooltip:Hide()
            ShowItem(itemKey, detail and detail.period)  -- keeps the shown period
        end
        Refresh()
    elseif Settings().popupAuction then
        if not frame then CreateWindow() end
        frame:Show()  -- OnShow goes to the item
        openedByAuction = true
    end
end

local function FollowHook(owner, name, toItemKey)
    if not (owner and owner[name]) then return end
    hooksecurefunc(owner, name, function(...)
        local ok, err = pcall(function(...) OnAuctionItem(toItemKey(...)) end, ...)
        if not ok then ns.Debug("auction item error", name, err) end
    end)
end

local function SameKey(itemKey) return itemKey end

FollowHook(C_AuctionHouse, "SendSearchQuery", SameKey)
FollowHook(C_AuctionHouse, "SendSellSearchQuery", SameKey)
-- The refresh button in Blizzard's window.
FollowHook(C_AuctionHouse, "RefreshItemSearchResults", SameKey)
FollowHook(C_AuctionHouse, "RefreshCommoditySearchResults", function(itemID)
    return C_AuctionHouse.MakeItemKey(itemID)
end)

local events = CreateFrame("Frame")
local hookedBrowse = false
events:RegisterEvent("AUCTION_HOUSE_SHOW")
events:RegisterEvent("AUCTION_HOUSE_CLOSED")
events:SetScript("OnEvent", function(_, event)
    if event == "AUCTION_HOUSE_SHOW" then
        -- Clicking a search result, in case the window shows results it already has without a search.
        -- AuctionHouseFrame is loaded on demand, so it's hooked here.
        if not hookedBrowse and AuctionHouseFrame then
            hookedBrowse = true
            FollowHook(AuctionHouseFrame, "SelectBrowseResult", function(result) return result and result.itemKey end)
        end
        return
    end
    auctionItem = nil
    if openedByAuction and detail and detail.auction then frame:Hide() end
    openedByAuction = false
end)
