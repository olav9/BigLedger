-- BigLedger: tracks auction house purchases, sales and listings. Vendors are in Vendor.lua.
--
-- Two sources:
--   * Live, at the auction house (retail C_AuctionHouse API):
--       - item buyouts: PlaceBid hook + AUCTION_HOUSE_PURCHASE_COMPLETED
--       - commodities: Start/ConfirmCommoditiesPurchase hooks + COMMODITY_PURCHASE_SUCCEEDED
--       - listings: PostItem/PostCommodity hooks, confirmed by AUCTION_HOUSE_AUCTION_CREATED
--         or the "Auction created." system message
--   * Mail, when it's collected (TakeInboxMoney/TakeInboxItem/AutoLootMailItem hooks):
--       - sales (seller invoices), dated by when the mail arrived
--       - purchases (buyer invoices); one already recorded live is matched instead of added again
--       - expired and cancelled auctions, with the deposit lost from the matching listing
-- Mail data is read from a cache built at the last MAIL_INBOX_UPDATE, since the take call may
-- already have changed the mail.

local ADDON, ns = ...

local PREFIX = "|cffe6c35cBigLedger|r: "
local DEBUG_LOG_MAX = 5000
local MAIL_DAYS = 30         -- auction house mail expires 30 days after it arrives
local CONFIRM_DEDUPE = 0.3   -- seconds: the two "auction created" signals for one post

ns.debugMode = false
ns.ICON = "Interface\\AddOns\\BigLedger\\Images\\ledger_icon_round"         -- the window's round portrait
ns.ICON_SMALL = "Interface\\AddOns\\BigLedger\\Images\\ledger_icon_small"  -- the minimap icon

-------------------------------------------------------------------------------
-- Helpers
-------------------------------------------------------------------------------

local function Print(msg)
    DEFAULT_CHAT_FRAME:AddMessage(PREFIX .. tostring(msg))
end
ns.Print = Print

local function SafeString(v)
    if issecretvalue and issecretvalue(v) then return "SECRET" end
    return tostring(v)
end

local function AppendDebugLog(msg)
    if not BigLedgerDB then return end
    local log = BigLedgerDB.debugLog
    log[#log + 1] = format("%s %.3f %s", date("%H:%M:%S"), GetTime(), msg)
    while #log > DEBUG_LOG_MAX do table.remove(log, 1) end
end

local function Debug(...)
    if not ns.debugMode then return end
    local parts = {}
    for i = 1, select("#", ...) do parts[i] = SafeString((select(i, ...))) end
    local msg = table.concat(parts, " ")
    Print("|cff999999" .. msg .. "|r")
    AppendDebugLog(msg)
end
ns.Debug = Debug

-- Every coin.
local function ExactMoney(copper)
    if not copper then return "?" end
    copper = floor(copper + 0.5)
    if GetMoneyString then
        local ok, s = pcall(GetMoneyString, copper, true)
        if ok and s then return s end
    end
    return format("%dg %02ds %02dc", floor(copper / 10000), floor(copper / 100) % 100, copper % 100)
end
ns.ExactMoney = ExactMoney

-- Rounded to silver from 1g and to gold from 1000g; parts that are 0 aren't shown.
local function Money(copper)
    if copper and copper >= 10000000 then
        copper = floor(copper / 10000 + 0.5) * 10000
    elseif copper and copper >= 10000 then
        copper = floor(copper / 100 + 0.5) * 100
    end
    return ExactMoney(copper)
end
ns.Money = Money

local function ItemInfo(itemID)
    if not itemID then return end
    local getInfo = (C_Item and C_Item.GetItemInfo) or GetItemInfo
    if not getInfo then return end
    local ok, name, link = pcall(getInfo, itemID)
    if ok then return name, link end
end
ns.ItemInfo = ItemInfo

local function NameFromLink(link)
    return type(link) == "string" and link:match("%[(.-)%]") or nil
end

-- The entry's plain item name, resolved from its item ID if it wasn't cached when recorded.
local function EntryName(e)
    if not e.item and e.itemID then
        local name, link = ItemInfo(e.itemID)
        e.item = name
        e.link = e.link or link
    end
    return e.item
end
ns.EntryName = EntryName

local function ItemIDFromLink(link)
    return type(link) == "string" and tonumber(link:match("item:(%d+)")) or nil
end
ns.ItemIDFromLink = ItemIDFromLink

-- Item IDs by name (account-wide, BigLedgerDB.itemIDs). Sale mails only carry a name, and a name
-- only resolves through the item cache, so IDs are learned from every link BigLedger sees.
local function LearnItem(name, itemID)
    if BigLedgerDB and type(name) == "string" and type(itemID) == "number" then
        BigLedgerDB.itemIDs[name] = itemID
    end
end

local function ItemIDForName(name)
    if not (name and BigLedgerDB) then return end
    local id = BigLedgerDB.itemIDs[name]
    if id then return id end
    local _, link = ItemInfo(name)
    id = ItemIDFromLink(link)
    LearnItem(name, id)
    return id
end
ns.ItemIDForName = ItemIDForName

-- Gives the entry an item ID if one can be found, and learns its name from it.
local function ResolveEntryItem(e)
    if e.noItem then return end  -- gold or an enchant traded, or repairs
    local id = e.itemID or ItemIDFromLink(e.link)
    local name = EntryName(e)
    if id then LearnItem(name, id) else id = ItemIDForName(name) end
    e.itemID = id
end

-- Names still without an ID; LearnID only stores names in here, so the table stays small.
local unresolved = {}

-- Learns from every entry first, then fills in the entries without an ID.
local function BackfillItems()
    if not ns.char then return end
    for _, e in ipairs(ns.char.entries) do
        local id = e.itemID or ItemIDFromLink(e.link)
        if id then LearnItem(EntryName(e), id) end
    end
    wipe(unresolved)
    for _, e in ipairs(ns.char.entries) do
        if not e.itemID then ResolveEntryItem(e) end
        if not e.itemID and not e.noItem and EntryName(e) then unresolved[EntryName(e)] = true end
    end
end

local function ScanBags(first, last)
    if not (C_Container and C_Container.GetContainerNumSlots and C_Container.GetContainerItemInfo) then return end
    for bag = first, last do
        local ok, n = pcall(C_Container.GetContainerNumSlots, bag)
        for slot = 1, (ok and n) or 0 do
            local ok2, info = pcall(C_Container.GetContainerItemInfo, bag, slot)
            if ok2 and info and info.hyperlink and info.itemID then
                LearnItem(NameFromLink(info.hyperlink), info.itemID)
            end
        end
    end
end

local function BagSlots()
    return NUM_TOTAL_EQUIPPED_BAG_SLOTS or NUM_BAG_SLOTS or 4
end

-- Turns a format string such as "Auction expired: %s" into a pattern capturing the %s.
local function FormatToPattern(fmt)
    if type(fmt) ~= "string" then return end
    local pattern = fmt:gsub("[%(%)%.%+%-%*%?%[%]%^%$]", "%%%0"):gsub("%%s", "(.+)")
    return "^" .. pattern .. "$"
end

-------------------------------------------------------------------------------
-- Saved variables
-------------------------------------------------------------------------------

local function CharacterKey()
    local name, realm = UnitFullName("player")
    realm = realm or GetRealmName() or "?"
    return (name or "?") .. "-" .. realm:gsub("%s", "")
end

local RULESETS = {
    { rule = "PvPRuleset", label = "PvP" },
    { rule = "RPRuleset", label = "RP" },
    { rule = "HardcoreRuleset", label = "HC" },
}

-- The auction house this character uses, e.g. "PvP Horde". WoW Forever shares auction houses between
-- all realms with the same ruleset, per faction. Elsewhere it's the realm and faction.
-- nil if the game doesn't say.
local function Economy()
    local faction = UnitFactionGroup("player")
    if not faction then return end
    if not (RegionalUniqueNamesEnabled and RegionalUniqueNamesEnabled()) then
        local realm = GetRealmName()
        return realm and (realm .. " " .. faction)
    end
    if not (C_GameRules and C_GameRules.IsGameRuleActive and Enum.GameRule) then return end
    local active = {}
    for _, r in ipairs(RULESETS) do
        local rule = Enum.GameRule[r.rule]
        if rule and C_GameRules.IsGameRuleActive(rule) then active[#active + 1] = r.label end
    end
    return (#active > 0 and table.concat(active, "-") or "PvE") .. " " .. faction
end

-- Saved on the character, so other characters know whether they share its auction house.
local function SaveEconomy()
    local ok, economy = pcall(Economy)
    if ok and economy then ns.char.economy = economy end
    Debug("economy", ok, economy, "saved", ns.char.economy)
end

-- [key] = character data for every character sharing this one's auction house, itself included.
-- Characters that haven't logged in since the economy was saved are left out.
function ns.EconomyCharacters()
    local list = {}
    for key, char in pairs(BigLedgerDB.characters) do
        if char == ns.char or (char.economy and char.economy == ns.char.economy) then
            list[key] = char
        end
    end
    return list
end

local function InitDB()
    BigLedgerDB = BigLedgerDB or {}
    BigLedgerDB.characters = BigLedgerDB.characters or {}
    BigLedgerDB.debugLog = BigLedgerDB.debugLog or {}
    BigLedgerDB.itemIDs = BigLedgerDB.itemIDs or {}
    local key = CharacterKey()
    local char = BigLedgerDB.characters[key] or {}
    char.entries = char.entries or {}
    BigLedgerDB.characters[key] = char
    ns.char, ns.charKey = char, key
    ns.debugMode = BigLedgerDB.debugMode or false
end

-- Adds an entry, keeping the list sorted by time (mail entries can be dated in the past).
local function AddEntry(entry, when)
    entry.time = when or time()
    entry.recorded = time()
    ResolveEntryItem(entry)
    local entries = ns.char.entries
    local pos = #entries + 1
    while pos > 1 and (entries[pos - 1].time or 0) > entry.time do pos = pos - 1 end
    table.insert(entries, pos, entry)
    Debug("entry", entry.kind, entry.source, EntryName(entry) or entry.itemID, "x" .. SafeString(entry.count),
        "price", entry.price, "net", entry.net, "cut", entry.cut, "deposit", entry.deposit,
        "player", entry.player, "time", date("%m-%d %H:%M", entry.time))
    if ns.RefreshWindow then ns.RefreshWindow() end
    return entry
end
ns.AddEntry = AddEntry

-- What the entry counts as for money: "sale", "purchase", or nil. A traded item is one if money went the other
-- way (it then has a price).
function ns.MoneyKind(e)
    if e.kind == "sale" or e.kind == "purchase" then return e.kind end
    if e.kind == "repair" then return "purchase" end  -- money spent
    if e.kind == "trade" and e.price then
        -- A "Gold" event is money itself: given (out) is spent, received is earned.
        if e.goldOnly then return e.out and "purchase" or "sale" end
        return e.out and "sale" or "purchase"
    end
end

function ns.RemoveEntry(entry)
    local entries = ns.char.entries
    for i = #entries, 1, -1 do
        if entries[i] == entry then table.remove(entries, i) break end
    end
    if ns.RefreshWindow then ns.RefreshWindow() end
end

-- The oldest listing of this item with units still open.
local function OpenListing(name)
    for _, e in ipairs(ns.char.entries) do
        if e.kind == "listing" and (e.open or 0) > 0 and EntryName(e) == name then return e end
    end
end

-- Takes units off listings of this item; returns the share of their deposits.
local function CloseListings(name, count)
    if not name then return 0, false end
    local deposit, left = 0, count or 1
    while left > 0 do
        local listing = OpenListing(name)
        if not listing then break end
        local n = min(left, listing.open)
        listing.open = listing.open - n
        left = left - n
        if listing.deposit and (listing.count or 0) > 0 then
            deposit = deposit + listing.deposit * n / listing.count
        end
    end
    return deposit, left < (count or 1)
end

-------------------------------------------------------------------------------
-- Live auction house tracking
-------------------------------------------------------------------------------

local searchResults = {}  -- [auctionID] = { link, itemID, quantity, buyout }
local bids = {}           -- [auctionID] = { amount, info }
local commodity           -- the commodity purchase in progress
local posts = {}          -- posts waiting for "auction created", oldest first
local lastConfirm = 0

local function OnSearchResults(itemKey)
    if not (C_AuctionHouse and itemKey) then return end
    local ok, n = pcall(C_AuctionHouse.GetNumItemSearchResults, itemKey)
    if not ok or not n then return end
    for i = 1, n do
        local ok2, r = pcall(C_AuctionHouse.GetItemSearchResultInfo, itemKey, i)
        if ok2 and r and r.auctionID then
            searchResults[r.auctionID] = {
                link = r.itemLink, itemID = itemKey.itemID,
                quantity = r.quantity, buyout = r.buyoutAmount,
            }
        end
    end
end

local function OnPlaceBid(auctionID, amount)
    local info = searchResults[auctionID]
    bids[auctionID] = { amount = amount, info = info }
    Debug("PlaceBid", auctionID, amount, info and info.link, "buyout", info and info.buyout)
end

local function OnPurchaseCompleted(auctionID)
    -- Commodity purchases fire this with auction ID 0; they're recorded by COMMODITY_PURCHASE_SUCCEEDED.
    if auctionID == 0 then return end
    local bid = bids[auctionID]
    bids[auctionID] = nil
    if not bid then
        Debug("purchase completed for an unknown auction", auctionID)
        return
    end
    local info = bid.info or {}
    if info.buyout and bid.amount < info.buyout then
        Debug("bid placed, not a buyout", auctionID, bid.amount)
        return
    end
    local count = info.quantity or 1
    AddEntry({
        kind = "purchase", source = "ah",
        item = NameFromLink(info.link), link = info.link, itemID = info.itemID,
        count = count, price = bid.amount, unmailed = count,
    })
end

local function OnStartCommodities(itemID, quantity)
    commodity = { itemID = itemID, quantity = quantity }
    Debug("StartCommoditiesPurchase", itemID, quantity)
end

local function OnCommodityPrice(unitPrice, totalPrice)
    if commodity then commodity.unitPrice, commodity.total = unitPrice, totalPrice end
    Debug("commodity price", unitPrice, totalPrice)
end

local function OnConfirmCommodities(itemID, quantity)
    if not commodity or commodity.itemID ~= itemID then commodity = { itemID = itemID } end
    commodity.quantity = quantity or commodity.quantity
    commodity.confirmed = true
    Debug("ConfirmCommoditiesPurchase", itemID, quantity)
end

local function OnCommoditySucceeded()
    local c = commodity
    commodity = nil
    if not (c and c.confirmed) then
        Debug("commodity purchase succeeded with nothing pending")
        return
    end
    local name, link = ItemInfo(c.itemID)
    AddEntry({
        kind = "purchase", source = "ah",
        item = name, link = link, itemID = c.itemID, count = c.quantity,
        price = c.total, priceFromMail = c.total == nil or nil, unmailed = c.quantity,
    })
end

local function ItemLocationInfo(location)
    if not C_Item then return end
    local link, itemID
    if C_Item.GetItemLink then
        local ok, v = pcall(C_Item.GetItemLink, location)
        if ok and type(v) == "string" then link = v end
    end
    if C_Item.GetItemID then
        local ok, v = pcall(C_Item.GetItemID, location)
        if ok and type(v) == "number" then itemID = v end
    end
    return link, itemID
end

local function OnPostItem(location, duration, quantity, bid, buyout)
    local link, itemID = ItemLocationInfo(location)
    local ok, deposit = pcall(C_AuctionHouse.CalculateItemDeposit, location, duration, quantity)
    posts[#posts + 1] = {
        kind = "listing", source = "ah", item = NameFromLink(link), link = link, itemID = itemID,
        count = quantity or 1, price = buyout, bid = bid, duration = duration,
        deposit = ok and type(deposit) == "number" and deposit or nil,
    }
    Debug("PostItem", link, quantity, "bid", bid, "buyout", buyout, "duration", duration, "deposit", deposit)
end

local function OnPostCommodity(location, duration, quantity, unitPrice)
    local link, itemID = ItemLocationInfo(location)
    local ok, deposit = pcall(C_AuctionHouse.CalculateCommodityDeposit, itemID, duration, quantity)
    posts[#posts + 1] = {
        kind = "listing", source = "ah", item = NameFromLink(link), link = link, itemID = itemID,
        count = quantity or 1, unitPrice = unitPrice, price = unitPrice and quantity and unitPrice * quantity,
        duration = duration, deposit = ok and type(deposit) == "number" and deposit or nil,
    }
    Debug("PostCommodity", link, quantity, "unit", unitPrice, "duration", duration, "deposit", deposit)
end

-- Both AUCTION_HOUSE_AUCTION_CREATED and the "Auction created." message may come for one post.
local function ConfirmPost(reason)
    local now = GetTime()
    if now - lastConfirm < CONFIRM_DEDUPE then return end
    lastConfirm = now
    local post = table.remove(posts, 1)
    Debug("auction created (" .. reason .. ")", post and post.link or "nothing pending")
    if post then
        post.open = post.count
        AddEntry(post)
    end
end

local function HookAuctionHouse()
    if not C_AuctionHouse then return end
    local hooks = {
        PlaceBid = OnPlaceBid,
        StartCommoditiesPurchase = OnStartCommodities,
        ConfirmCommoditiesPurchase = OnConfirmCommodities,
        PostItem = OnPostItem,
        PostCommodity = OnPostCommodity,
    }
    for name, fn in pairs(hooks) do
        if C_AuctionHouse[name] then
            hooksecurefunc(C_AuctionHouse, name, function(...)
                local ok, err = pcall(fn, ...)
                if not ok then Debug("hook error", name, err) end
            end)
        end
    end
end

-------------------------------------------------------------------------------
-- Mailbox
-------------------------------------------------------------------------------

local inbox = {}    -- [index] = snapshot of that mail at the last inbox update
local pending = {}  -- [index] = true once recorded, until the next inbox update
-- A mail can still be listed, money and all, in updates after it was taken, and be taken again. Mails have no
-- ID, so these count them by contents: identical mails can never be recorded more often than they're listed.
local listed = {}   -- [mail key] = how many the inbox holds
local booked = {}   -- [mail key] = how many of those are recorded
local EXPIRED_PATTERN = FormatToPattern(AUCTION_EXPIRED_MAIL_SUBJECT)
local CANCELLED_PATTERN = FormatToPattern(AUCTION_REMOVED_MAIL_SUBJECT)

local function ReadMail(i)
    local _, _, sender, subject, money, _, daysLeft, itemCount, _, wasReturned, textCreated = GetInboxHeaderInfo(i)
    local mail = {
        sender = sender, subject = subject, money = money or 0, itemCount = itemCount or 0,
        daysLeft = daysLeft, wasReturned = wasReturned, textCreated = textCreated,
    }
    -- When the mail arrived: auction house mail lasts MAIL_DAYS.
    if type(daysLeft) == "number" then
        mail.arrived = floor(time() - max(0, MAIL_DAYS - daysLeft) * 86400)
    end
    if GetInboxInvoiceInfo then
        local ok, invoiceType, itemName, playerName, bid, buyout, deposit, consignment,
            _, _, _, count = pcall(GetInboxInvoiceInfo, i)
        if ok and invoiceType then
            mail.invoiceType = invoiceType
            mail.itemName = itemName
            mail.playerName = playerName
            mail.bid = bid
            mail.buyout = buyout
            mail.deposit = deposit
            mail.consignment = consignment
            mail.count = count
        end
    end
    if type(subject) == "string" then
        local expired = EXPIRED_PATTERN and subject:match(EXPIRED_PATTERN)
        local cancelled = CANCELLED_PATTERN and subject:match(CANCELLED_PATTERN)
        local captured = expired or cancelled
        if captured then
            mail.returnKind = expired and "expired" or "cancelled"
            -- "Sage's Tea (194)": the subject carries the whole returned count; attachments are stacks.
            local name, count = captured:match("^(.-) %((%d+)%)$")
            mail.returnName = name or captured
            mail.returnCount = tonumber(count)
        end
    end
    if mail.itemCount > 0 then
        mail.itemLink = GetInboxItemLink and GetInboxItemLink(i, 1)
        if GetInboxItem then
            local name, _, _, count = GetInboxItem(i, 1)
            mail.attachName, mail.attachCount = name, count
        end
    end
    return mail
end

local function MailKey(mail)
    return strjoin("|", tostringall(mail.subject, mail.invoiceType, mail.itemName, mail.count, mail.bid, mail.deposit))
end

-- Whether the mail is still to be recorded, and marks it as recorded.
local function BookMail(i)
    local mail = inbox[i]
    if pending[i] then return false end
    pending[i] = true
    local key = MailKey(mail)
    if (booked[key] or 0) >= (listed[key] or 0) then
        Debug("mail", i, "already recorded", mail.subject)
        return false
    end
    booked[key] = (booked[key] or 0) + 1
    return true
end

-- Mails that left the inbox were the recorded ones.
local function CountMails()
    local counts = {}
    for _, mail in ipairs(inbox) do
        local key = MailKey(mail)
        counts[key] = (counts[key] or 0) + 1
    end
    for key, n in pairs(booked) do
        local left = n - max(0, (listed[key] or 0) - (counts[key] or 0))
        booked[key] = left > 0 and left or nil
    end
    listed = counts
end

local function ScanInbox()
    wipe(inbox)
    wipe(pending)
    local n = GetInboxNumItems and GetInboxNumItems() or 0
    for i = 1, n do
        local mail = ReadMail(i)
        inbox[i] = mail
        if mail.invoiceType or mail.returnKind then
            Debug("mail", i, mail.subject, "| days left", mail.daysLeft, "| invoice", mail.invoiceType,
                mail.itemName, "x" .. SafeString(mail.count), "bid", mail.bid, "buyout", mail.buyout,
                "deposit", mail.deposit, "cut", mail.consignment, "money", mail.money,
                "player", mail.playerName, "items", mail.itemCount, mail.attachName,
                "x" .. SafeString(mail.attachCount))
        end
    end
    CountMails()
end

local function RecordSale(i)
    local mail = inbox[i]
    if not mail or mail.invoiceType ~= "seller" or mail.money <= 0 or not BookMail(i) then return end
    CloseListings(mail.itemName, mail.count or 1)
    AddEntry({
        kind = "sale", source = "mail",
        item = mail.itemName, count = mail.count, price = mail.bid,
        cut = mail.consignment, deposit = mail.deposit, net = mail.money, player = mail.playerName,
    }, mail.arrived)
end

-- Whether the mail is of purchases already recorded live, which then stop waiting for it. A purchase of the same
-- count and price comes first; otherwise the mail may cover several purchases, or a part of one.
local function MatchLivePurchase(name, count, price)
    if not name then return false end
    local waiting, total = {}, 0
    for i = #ns.char.entries, 1, -1 do
        local e = ns.char.entries[i]
        if e.kind == "purchase" and (e.unmailed or 0) > 0 and EntryName(e) == name then
            if e.unmailed == count and e.price == price then
                waiting, total = { e }, count
                break
            end
            waiting[#waiting + 1] = e
            total = total + e.unmailed
        end
    end
    if total < count then return false end
    for _, e in ipairs(waiting) do
        if count <= 0 then break end
        local n = min(count, e.unmailed)
        count = count - n
        e.unmailed = e.unmailed > n and e.unmailed - n or nil
        if e.priceFromMail and price then
            e.price = (e.price or 0) + price
            price = nil
        end
    end
    return true
end

local function RecordPurchase(i)
    local mail = inbox[i]
    if not mail or mail.invoiceType ~= "buyer" or not BookMail(i) then return end
    local name = mail.itemName or mail.attachName
    local count = mail.count or mail.attachCount or 1
    if MatchLivePurchase(name, count, mail.bid) then
        Debug("purchase mail matched a live purchase", name, "x" .. count)
        return
    end
    AddEntry({
        kind = "purchase", source = "mail",
        item = name, link = mail.itemLink, count = count, price = mail.bid, player = mail.playerName,
    }, mail.arrived)
end

local function RecordReturn(i)
    local mail = inbox[i]
    if not mail or not mail.returnKind or not BookMail(i) then return end
    local name = mail.attachName or mail.returnName
    local count = mail.returnCount or mail.attachCount or 1
    -- Only the share of listings BigLedger saw is known; units listed before tracking add nothing.
    local deposit, matched = CloseListings(name, count)
    AddEntry({
        kind = mail.returnKind, source = "mail",
        item = name, link = mail.itemLink, count = count,
        deposit = matched and floor(deposit + 0.5) or nil,
    }, mail.arrived)
end

local function HookMail()
    if TakeInboxMoney then
        hooksecurefunc("TakeInboxMoney", function(i) RecordSale(i) end)
    end
    if TakeInboxItem then
        -- Only the last attachment counts, so a multi-item mail books once.
        hooksecurefunc("TakeInboxItem", function(i)
            local mail = inbox[i]
            if mail and mail.itemCount <= 1 then
                RecordPurchase(i)
                RecordReturn(i)
            end
        end)
    end
    if AutoLootMailItem then
        hooksecurefunc("AutoLootMailItem", function(i)
            RecordSale(i)
            RecordPurchase(i)
            RecordReturn(i)
        end)
    end
end

-------------------------------------------------------------------------------
-- Probe: which auction house API does this client have?
-------------------------------------------------------------------------------

local PROBE_GLOBALS = {
    "QueryAuctionItems", "GetAuctionItemInfo", "PlaceAuctionBid", "PostAuction",
    "GetInboxInvoiceInfo", "TakeInboxMoney", "TakeInboxItem", "AutoLootMailItem",
}
local PROBE_RETAIL = {
    "PlaceBid", "StartCommoditiesPurchase", "ConfirmCommoditiesPurchase",
    "PostItem", "PostCommodity", "SendSearchQuery", "GetItemSearchResultInfo",
    "CalculateItemDeposit", "CalculateCommodityDeposit",
}

local function Probe()
    local _, build, _, interface = GetBuildInfo()
    Print(format("build %s, interface %s", SafeString(build), SafeString(interface)))
    local have = {}
    for _, name in ipairs(PROBE_GLOBALS) do
        have[#have + 1] = name .. (_G[name] and " |cff00ff00yes|r" or " |cffff4040no|r")
    end
    Print("globals: " .. table.concat(have, ", "))
    if C_AuctionHouse then
        wipe(have)
        for _, name in ipairs(PROBE_RETAIL) do
            have[#have + 1] = name .. (C_AuctionHouse[name] and " |cff00ff00yes|r" or " |cffff4040no|r")
        end
        Print("C_AuctionHouse: " .. table.concat(have, ", "))
    else
        Print("C_AuctionHouse: |cffff4040missing|r")
    end
end

-------------------------------------------------------------------------------
-- Listing
-------------------------------------------------------------------------------

local KIND_TEXT = {
    sale = "|cff40ff40sold|r",
    purchase = "|cffff8040bought|r",
    listing = "|cff80c0fflisted|r",
    expired = "|cffa0a0a0expired|r",
    cancelled = "|cffa0a0a0cancelled|r",
    disenchant = "|cffc080ffdisenchanted|r",
    trade = "|cffffd040traded|r",
    repair = "|cffff8040paid for|r",
}

local function ListEntries(n)
    local entries = ns.char.entries
    if #entries == 0 then
        Print("nothing recorded yet.")
        return
    end
    local earned, spent, lost = 0, 0, 0
    for _, e in ipairs(entries) do
        -- Price minus cut: the mail's money also returns the listing deposit, which isn't profit.
        local kind = ns.MoneyKind(e)
        if kind == "sale" then earned = earned + (e.price and (e.price - (e.cut or 0)) or e.net or 0)
        elseif kind == "purchase" then spent = spent + (e.price or 0)
        elseif e.kind == "expired" or e.kind == "cancelled" then lost = lost + (e.deposit or 0) end
    end
    for i = max(1, #entries - n + 1), #entries do
        local e = entries[i]
        EntryName(e)
        local what = (e.link or e.item or ("item " .. SafeString(e.itemID)))
            .. ((e.count and e.count > 1) and (" x" .. e.count) or "")
        local text
        if e.kind == "sale" then
            text = "for " .. Money(e.net or e.price)
        elseif e.kind == "purchase" or e.kind == "repair" then
            text = "for " .. Money(e.price)
        elseif e.kind == "listing" then
            text = "for " .. Money(e.price) .. (e.deposit and (", deposit " .. Money(e.deposit)) or "")
        elseif e.kind == "disenchant" then
            text = "into " .. ns.MaterialsText(e.materials)
        elseif e.kind == "trade" then
            text = (e.out and "to " or "from ") .. SafeString(e.player) .. (e.price and (" for " .. Money(e.price)) or "")
        else
            text = e.deposit and ("deposit lost " .. Money(e.deposit)) or ""
        end
        if e.source == "vendor" then text = text .. " (vendor)" end
        Print(format("%s  %s %s %s", date("%m-%d %H:%M", e.time), KIND_TEXT[e.kind] or e.kind, what, text))
    end
    Print(format("total: earned %s, spent %s, deposits lost %s", Money(earned), Money(spent), Money(lost)))
end

-------------------------------------------------------------------------------
-- Events
-------------------------------------------------------------------------------

local frame = CreateFrame("Frame")
local handlers = {}

local function RefreshSoon()
    if ns.refreshPending or not ns.RefreshWindow then return end
    ns.refreshPending = true
    C_Timer.After(0.2, function()
        ns.refreshPending = false
        ns.RefreshWindow()
    end)
end

local function LearnFromBags()
    pcall(ScanBags, 0, BagSlots())
    BackfillItems()
    RefreshSoon()
end

function handlers.PLAYER_LOGIN()
    SaveEconomy()
    -- Class, race and sex, for the character menu's colours and icons.
    local _, class = UnitClass("player")
    if class then ns.char.class = class end
    local _, race = UnitRace("player")
    if race then ns.char.race = race end
    local sex = UnitSex("player")
    if sex == 2 or sex == 3 then ns.char.sex = sex end
    LearnFromBags()
    ns.UpdateMinimapButton()
end

handlers.BAG_UPDATE_DELAYED = LearnFromBags

function handlers.BANKFRAME_OPENED()
    pcall(ScanBags, -1, -1)
    pcall(ScanBags, BagSlots() + 1, BagSlots() + (NUM_BANKBAGSLOTS or 7))
    BackfillItems()
    RefreshSoon()
end

-- An item the game showed or loaded: if its name is one BigLedger couldn't resolve, learn its ID.
-- If the item isn't cached yet, GET_ITEM_INFO_RECEIVED calls this again once it is.
local function LearnID(itemID)
    if type(itemID) ~= "number" or not next(unresolved) then return end
    local name = ItemInfo(itemID)
    if name and unresolved[name] then
        Debug("learned item ID", name, itemID)
        LearnItem(name, itemID)
        BackfillItems()
        RefreshSoon()
    end
end

function handlers.GET_ITEM_INFO_RECEIVED(itemID)
    LearnID(itemID)
    RefreshSoon()  -- links the window asked for may have arrived
end

local function LearnFromBrowse()
    if not next(unresolved) then return end
    local ok, results = pcall(C_AuctionHouse.GetBrowseResults)
    if not ok or type(results) ~= "table" then return end
    for _, r in ipairs(results) do
        if r.itemKey then LearnID(r.itemKey.itemID) end
    end
end
handlers.AUCTION_HOUSE_BROWSE_RESULTS_UPDATED = LearnFromBrowse
handlers.AUCTION_HOUSE_BROWSE_RESULTS_ADDED = LearnFromBrowse
handlers.COMMODITY_SEARCH_RESULTS_UPDATED = LearnID

local function HookTooltips()
    if not (TooltipDataProcessor and Enum.TooltipDataType) then return end
    TooltipDataProcessor.AddTooltipPostCall(Enum.TooltipDataType.Item, function(_, data)
        if data and data.id then pcall(LearnID, data.id) end
    end)
end

function handlers.ADDON_LOADED(name)
    if name ~= ADDON then return end
    InitDB()
    HookMail()
    HookAuctionHouse()
    HookTooltips()
    frame:UnregisterEvent("ADDON_LOADED")
end

function handlers.MAIL_INBOX_UPDATE()
    ScanInbox()
end
handlers.MAIL_SHOW = handlers.MAIL_INBOX_UPDATE

function handlers.ITEM_SEARCH_RESULTS_UPDATED(itemKey)
    OnSearchResults(itemKey)
    LearnID(itemKey and itemKey.itemID)
end
handlers.ITEM_SEARCH_RESULTS_ADDED = handlers.ITEM_SEARCH_RESULTS_UPDATED
handlers.AUCTION_HOUSE_PURCHASE_COMPLETED = OnPurchaseCompleted
handlers.COMMODITY_PRICE_UPDATED = OnCommodityPrice
handlers.COMMODITY_PURCHASE_SUCCEEDED = OnCommoditySucceeded

function handlers.COMMODITY_PURCHASE_FAILED()
    Debug("commodity purchase failed")
    commodity = nil
end

function handlers.AUCTION_HOUSE_AUCTION_CREATED()
    ConfirmPost("event")
end

function handlers.AUCTION_HOUSE_CLOSED()
    if #posts > 0 then Debug("auction house closed with", #posts, "unconfirmed posts") end
    wipe(posts)
    wipe(bids)
    wipe(searchResults)
    commodity = nil
end

function handlers.CHAT_MSG_SYSTEM(msg)
    if type(msg) ~= "string" or (issecretvalue and issecretvalue(msg)) then return end
    if ERR_AUCTION_STARTED and msg == ERR_AUCTION_STARTED then
        ConfirmPost("message")
        return
    end
    local soldPattern = FormatToPattern(ERR_AUCTION_SOLD_S)
    local item = soldPattern and msg:match(soldPattern)
    if item then Debug("sold notice", item) end
end

frame:SetScript("OnEvent", function(_, event, ...)
    local handler = handlers[event]
    if handler then
        local ok, err = pcall(handler, ...)
        if not ok then Debug("error in", event, err) end
    else
        local args = {}
        for i = 1, select("#", ...) do args[i] = SafeString((select(i, ...))) end
        Debug("event", event, table.concat(args, " "))
    end
end)

frame:RegisterEvent("ADDON_LOADED")
local EVENTS = {
    "MAIL_SHOW", "MAIL_INBOX_UPDATE", "CHAT_MSG_SYSTEM",
    "PLAYER_LOGIN", "BAG_UPDATE_DELAYED", "BANKFRAME_OPENED", "GET_ITEM_INFO_RECEIVED",
    "AUCTION_HOUSE_BROWSE_RESULTS_UPDATED", "AUCTION_HOUSE_BROWSE_RESULTS_ADDED",
    "COMMODITY_SEARCH_RESULTS_UPDATED",
    "ITEM_SEARCH_RESULTS_UPDATED", "ITEM_SEARCH_RESULTS_ADDED",
    "AUCTION_HOUSE_PURCHASE_COMPLETED", "COMMODITY_PRICE_UPDATED",
    "COMMODITY_PURCHASE_SUCCEEDED", "COMMODITY_PURCHASE_FAILED",
    "AUCTION_HOUSE_AUCTION_CREATED", "AUCTION_HOUSE_CLOSED",
    -- Only logged in debug mode, to learn how this client behaves.
    "AUCTION_HOUSE_SHOW", "AUCTION_HOUSE_SHOW_ERROR", "AUCTION_HOUSE_SHOW_NOTIFICATION",
    "AUCTION_CANCELED", "OWNED_AUCTIONS_UPDATED",
}
for _, event in ipairs(EVENTS) do
    pcall(frame.RegisterEvent, frame, event)  -- not every client has every event
end

-------------------------------------------------------------------------------
-- Slash commands
-------------------------------------------------------------------------------

SLASH_BIGLEDGER1 = "/bl"
SLASH_BIGLEDGER2 = "/bigledger"
SlashCmdList.BIGLEDGER = function(input)
    local cmd, rest = (input or ""):lower():match("^%s*(%S*)%s*(.-)%s*$")
    if cmd == "" then
        ns.ToggleWindow()
    elseif cmd == "list" then
        ListEntries(tonumber(rest) or 20)
    elseif cmd == "minimap" then
        ns.ToggleMinimapButton()
    elseif cmd == "probe" then
        Probe()
    elseif cmd == "debug" then
        ns.debugMode = not ns.debugMode
        BigLedgerDB.debugMode = ns.debugMode
        local _, build, _, interface = GetBuildInfo()
        local _, class = UnitClass("player")
        local version = C_AddOns and C_AddOns.GetAddOnMetadata(ADDON, "Version")
        AppendDebugLog(format("=== debug %s | %s %s | build %s, interface %s | version %s",
            ns.debugMode and "on" or "off", CharacterKey(), SafeString(class),
            SafeString(build), SafeString(interface), SafeString(version)))
        Print("debug " .. (ns.debugMode and "on" or "off"))
    elseif cmd == "log" and rest == "clear" then
        wipe(BigLedgerDB.debugLog)
        Print("debug log cleared")
    else
        Print("/bl (window) | list [N] | minimap | probe | debug | log clear")
    end
end
