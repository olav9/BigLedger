-- Tracks what the player crafts, and estimates crafting cost from what the ingredients were bought for.
-- Loaded after BigLedger.lua; provides ns.CraftCost and ns.CraftTotals.
--
-- Known recipes are saved account-wide (BigLedgerDB.recipes) when a profession window is open:
-- [recipeID] = { item = outputItemID, min, max, reagents = { { id, count }, ... }, profession = name, skillLine = its ID }.
-- The cost isn't part of Profit: the ingredients already count there as purchases.

local ADDON, ns = ...

local CRAFT_GRACE = 5     -- seconds after a craft in which a reported item is its result
local AUCTION_CUT = 0.05
local MERGE_WINDOW = 300  -- seconds: crafts of a recipe this close together share a record
ns.CRAFT_DAYS = 30        -- crafting costs are also shown for this many days, and estimates use their yield
local LEARN_DELAY = 0.5   -- seconds: merges the burst of updates when a profession opens

local learned = {}        -- [recipeID] = true once saved this session
local learnPending = false

-------------------------------------------------------------------------------
-- Learning recipes
-------------------------------------------------------------------------------

local noProfession = {}   -- [recipeID] = true when the game didn't tell, until recipes are learned again

-- A profession's name and ID, without the expansion ("Tailoring", not "Classic Tailoring"), or nil.
local function BaseProfession(info)
    if type(info) ~= "table" then return end
    local name, id = info.parentProfessionName, info.parentProfessionID
    if not name or name == "" then name, id = info.professionName, info.professionID end
    if name and name ~= "" then return name, id end
end

-- Saves the recipe's profession in it. windowOpen: it's in the profession window, so that one will do.
local function SetProfession(recipeID, recipe, windowOpen)
    local name, id
    if C_TradeSkillUI and C_TradeSkillUI.GetProfessionInfoByRecipeID then
        local ok, info = pcall(C_TradeSkillUI.GetProfessionInfoByRecipeID, recipeID)
        if ok then name, id = BaseProfession(info) end
    end
    if not name and windowOpen and C_TradeSkillUI.GetBaseProfessionInfo then
        local ok, info = pcall(C_TradeSkillUI.GetBaseProfessionInfo)
        if ok then name, id = BaseProfession(info) end
    end
    recipe.profession, recipe.skillLine = name, id
    noProfession[recipeID] = not name or nil
end

-- The recipe's profession, or nil. Recipes saved before professions were ask the game for it.
local function RecipeProfession(recipeID, recipe)
    if not recipe.profession and not noProfession[recipeID] then SetProfession(recipeID, recipe) end
    return recipe.profession
end

local function ReadRecipe(recipeID)
    local ok, schematic = pcall(C_TradeSkillUI.GetRecipeSchematic, recipeID, false)
    if not ok or not schematic then return end

    local item = schematic.outputItemID
    if not item and C_TradeSkillUI.GetRecipeOutputItemData then
        local ok2, output = pcall(C_TradeSkillUI.GetRecipeOutputItemData, recipeID)
        item = ok2 and output and (output.itemID or ns.ItemIDFromLink(output.hyperlink)) or nil
    end
    if not item then return end  -- enchants and the like make no item

    local basic = Enum.CraftingReagentType and Enum.CraftingReagentType.Basic or 1
    local reagents = {}
    for _, slot in ipairs(schematic.reagentSlotSchematics or {}) do
        local reagent = slot.reagents and slot.reagents[1]
        if slot.reagentType == basic and reagent and reagent.itemID then
            reagents[#reagents + 1] = { id = reagent.itemID, count = slot.quantityRequired or 1 }
        end
    end
    if #reagents == 0 then return end
    local least = max(1, schematic.quantityMin or 1)
    return { item = item, min = least, max = max(least, schematic.quantityMax or least), reagents = reagents }
end

local function LearnRecipes()
    learnPending = false
    if not (BigLedgerDB and C_TradeSkillUI and C_TradeSkillUI.GetRecipeSchematic) then return end
    if C_TradeSkillUI.IsTradeSkillReady and not C_TradeSkillUI.IsTradeSkillReady() then return end
    -- Someone else's professions, opened from a chat link or the guild list.
    if C_TradeSkillUI.IsTradeSkillLinked and C_TradeSkillUI.IsTradeSkillLinked() then return end
    if C_TradeSkillUI.IsTradeSkillGuild and C_TradeSkillUI.IsTradeSkillGuild() then return end

    local getIDs = C_TradeSkillUI.GetAllRecipeIDs or C_TradeSkillUI.GetFilteredRecipeIDs
    local ids = getIDs and getIDs() or {}
    BigLedgerDB.recipes = BigLedgerDB.recipes or {}
    local saved, skipped = 0, 0
    for _, recipeID in ipairs(ids) do
        if not learned[recipeID] then
            local info = C_TradeSkillUI.GetRecipeInfo(recipeID)
            if info and info.learned then
                learned[recipeID] = true
                local recipe = ReadRecipe(recipeID)
                if recipe then SetProfession(recipeID, recipe, true) end
                BigLedgerDB.recipes[recipeID] = recipe
                if recipe then saved = saved + 1 else skipped = skipped + 1 end
            end
        end
    end
    if saved + skipped > 0 then
        ns.Debug("recipes: saved", saved, "without an item or ingredients", skipped, "of", #ids, "listed")
        if ns.RefreshWindow then ns.RefreshWindow() end
    end
end

local function LearnSoon()
    if learnPending then return end
    learnPending = true
    C_Timer.After(LEARN_DELAY, function()
        local ok, err = pcall(LearnRecipes)
        if not ok then ns.Debug("error learning recipes", err) end
    end)
end

-------------------------------------------------------------------------------
-- Cost
-------------------------------------------------------------------------------

-- Whether the time is from since up to till (nil: no end).
function ns.InRange(at, since, till)
    at = at or 0
    return at >= since and (not till or at < till)
end

-- [itemID] = { unit = price per unit, vendor, older or later = true }: the average of purchases in that time by every
-- character on the same auction house, else a vendor's current price, else the latest older purchase, else the
-- first later one.
local function PurchasePrices(since, till)
    local recent, older, later, prices = {}, {}, {}, {}
    for _, char in pairs(ns.EconomyCharacters()) do
        for _, e in ipairs(char.entries or {}) do
            local count = e.count or 1
            if ns.MoneyKind(e) == "purchase" and e.price and count > 0 then
                local id = e.itemID or ns.ItemIDFromLink(e.link)
                if id and ns.InRange(e.time, since, till) then
                    local r = recent[id] or { price = 0, count = 0 }
                    r.price, r.count = r.price + e.price, r.count + count
                    recent[id] = r
                elseif id then
                    local at = e.time or 0
                    if at >= since then
                        if not later[id] or at < later[id].time then later[id] = { time = at, unit = e.price / count } end
                    elseif not older[id] or at > older[id].time then
                        older[id] = { time = at, unit = e.price / count }
                    end
                end
            end
        end
    end
    for id, l in pairs(later) do prices[id] = { unit = l.unit, later = true } end
    for id, o in pairs(older) do prices[id] = { unit = o.unit, older = true } end
    for id, unit in pairs(BigLedgerDB.vendorPrices or {}) do prices[id] = { unit = unit, vendor = true } end
    for id, r in pairs(recent) do prices[id] = { unit = r.price / r.count } end
    return prices
end
ns.PurchasePrices = PurchasePrices

-- Where estimated prices can come from, for the options' menu: addons that scan the auction house.
-- available: whether the addon is loaded. price: an item's price per unit, or nil.
ns.PRICE_SOURCES = {
    { key = "none", text = "None" },
    { key = "auctionator", text = "Auctionator",
        available = function()
            local api = Auctionator and Auctionator.API and Auctionator.API.v1
            return api and api.GetAuctionPriceByItemID and true or false
        end,
        -- The lowest price at its latest scan.
        price = function(itemID) return Auctionator.API.v1.GetAuctionPriceByItemID("BigLedger", itemID) end },
}

-- The chosen price source, or nil with none or when its addon isn't loaded.
function ns.PriceSource()
    local key = ns.ui.Settings().priceSource
    for _, source in ipairs(ns.PRICE_SOURCES) do
        if source.key == key and source.price and source.available() then return source end
    end
end

function ns.PriceSourceName()
    local source = ns.PriceSource()
    return source and source.text or "scanned"
end

-- The line at the bottom of a list with amounts marked ~.
function ns.ScannedNote()
    return format("~ uses %s's latest prices", ns.PriceSourceName())
end

-- The item's price per unit from the chosen source, or nil.
function ns.MarketPrice(itemID)
    local source = itemID and ns.PriceSource()
    if not source then return end
    local ok, price = pcall(source.price, itemID)
    if ok and type(price) == "number" and price > 0 then return price end
end

-- Whether crafting uses the price source's prices, instead of what was paid for ingredients and sold for.
function ns.UseScannedCosts()
    return ns.ui.Settings().scannedCosts and ns.PriceSource() ~= nil or false
end

-- What selling one at the scanned price would bring after the auction house cut, or nil.
function ns.ScannedSale(itemID)
    local price = ns.MarketPrice(itemID)
    return price and price * (1 - AUCTION_CUT)
end

-- The auction price at which a sale only pays back that cost, after the cut. Deposits aren't in it: a sale returns them.
function ns.BreakEven(cost)
    return ceil(cost / (1 - AUCTION_CUT) - 0.001)  -- less a rounding error
end

-- An ingredient's price from the source, or a vendor's if that's lower. nil if it wasn't scanned.
local function ScannedPrice(itemID)
    local market, vendor = ns.MarketPrice(itemID), (BigLedgerDB.vendorPrices or {})[itemID]
    if vendor and market and vendor <= market then return { unit = vendor, vendor = true } end
    return market and { unit = market, market = true } or nil
end

-- ["since:till"] = { [recipeID] = { crafts, made } } over the tracked crafts of that time, or nil when they
-- have to be rebuilt
local yields

local yieldKeys = 0  -- times cached: "the last 30 days" starts later every second, so the cache is emptied now and then

-- The crafts and items made of each recipe from since up to till (nil: now). Records that miss items are left out.
local function YieldsIn(since, till)
    yields = yields or {}
    local key = since .. ":" .. tostring(till)
    if not yields[key] then
        yieldKeys = yieldKeys + 1
        if yieldKeys > 50 then yields, yieldKeys = {}, 1 end
        local list = {}
        for _, char in pairs(ns.EconomyCharacters()) do
            for _, c in ipairs(char.crafts or {}) do
                local known = BigLedgerDB.recipes[c.recipeID]
                if known and c.made >= c.crafts * known.min and ns.InRange(c.time, since, till) then
                    local y = list[c.recipeID] or { crafts = 0, made = 0 }
                    y.crafts, y.made = y.crafts + c.crafts, y.made + c.made
                    list[c.recipeID] = y
                end
            end
        end
        yields[key] = list
    end
    return yields[key]
end

-- Items per craft as measured, so bonus items (like the cooking talent's) count: the yield and the number of
-- crafts behind it, or nil without any. Only the recipe's own crafts count: those of the time asked for if there
-- were any, else all of them.
local function MeasuredYield(recipeID, since, till)
    local y = since and since > 0 and YieldsIn(since, till)[recipeID] or YieldsIn(0)[recipeID]
    if y then return y.made / y.crafts, y.crafts end
end

-- The cheapest recipe for the item, preferring one whose ingredients all have a price.
-- visiting holds the items being worked out, so recipes that make each other don't loop.
-- only: a recipe ID, to use that one. scanned: take the price source's prices before those paid.
local function CostOf(itemID, prices, visiting, only, scanned, since, till)
    if visiting[itemID] then return end
    visiting[itemID] = true
    local best
    for recipeID, recipe in pairs(BigLedgerDB.recipes or {}) do
        if recipe.item == itemID and (not only or recipeID == only) then
            local result = { recipeID = recipeID, total = 0, unknown = 0, parts = {}, min = recipe.min, max = recipe.max }
            for _, reagent in ipairs(recipe.reagents) do
                local part = { itemID = reagent.id, count = reagent.count }
                local price = scanned and ScannedPrice(reagent.id) or prices[reagent.id]
                if price then
                    part.unit, part.older, part.later = price.unit, price.older, price.later
                    part.vendor, part.market = price.vendor, price.market
                    result.market = result.market or part.market
                else
                    -- Never bought: what it costs to craft, if that's known.
                    local made = CostOf(reagent.id, prices, visiting, nil, scanned, since, till)
                    if made and made.unknown == 0 then
                        part.unit, part.crafted = made.unit, true
                        result.market = result.market or made.market
                    else
                        part.unit = ns.MarketPrice(reagent.id)
                        part.market = part.unit ~= nil
                        result.market = result.market or part.market
                    end
                end
                if part.unit then
                    result.total = result.total + part.unit * part.count
                else
                    result.unknown = result.unknown + 1
                end
                result.parts[#result.parts + 1] = part
            end
            -- Estimates are today's prices, so they go with the yield of the last CRAFT_DAYS, whatever the period.
            local measured, crafts
            if scanned then
                measured, crafts = MeasuredYield(recipeID, time() - ns.CRAFT_DAYS * 86400)
            else
                measured, crafts = MeasuredYield(recipeID, since, till)
            end
            result.yield, result.measured = measured or (recipe.min + recipe.max) / 2, crafts
            result.unit = result.total / result.yield
            if not best or result.unknown < best.unknown
                or (result.unknown == best.unknown and result.unit < best.unit) then
                best = result
            end
        end
    end
    visiting[itemID] = nil
    return best
end

-- What crafting one of the item costs at the prices paid from since up to till (nil: now), or nil without a known recipe: { unit = copper each,
-- total = copper per craft, min, max = items per craft by the recipe, yield = items per craft used for unit,
-- measured = the number of tracked crafts behind yield (nil: from the recipe; those of the time if there were any), unknown = ingredients without a price,
-- parts = { { itemID, count, unit, older, later, vendor, crafted, market }, ... }, recipeID,
-- market = whether an ingredient's price is from the price source }.
-- prices: from ns.PurchasePrices(since, till), to reuse them for many items. only: the recipe to use.
-- paid: use the prices paid, also when the crafting tab is set to scanned prices.
function ns.CraftCost(itemID, since, till, prices, only, paid)
    if not (itemID and BigLedgerDB and BigLedgerDB.recipes and next(BigLedgerDB.recipes)) then return end
    return CostOf(itemID, prices or PurchasePrices(since, till), {}, only, not paid and ns.UseScannedCosts(), since, till)
end

-- [itemID] = true for every item a known recipe makes. profession: only that one's recipes.
function ns.CraftedItems(profession)
    local items = {}
    for recipeID, recipe in pairs(BigLedgerDB.recipes or {}) do
        if not profession or RecipeProfession(recipeID, recipe) == profession then items[recipe.item] = true end
    end
    return items
end

-- The professions of the known recipes, by name: { { name, icon = texture or nil }, ... }.
function ns.Professions()
    local list, seen = {}, {}
    for recipeID, recipe in pairs(BigLedgerDB.recipes or {}) do
        local name = RecipeProfession(recipeID, recipe)
        if name and not seen[name] then
            seen[name] = true
            local ok, icon
            if recipe.skillLine and C_TradeSkillUI.GetTradeSkillTexture then
                ok, icon = pcall(C_TradeSkillUI.GetTradeSkillTexture, recipe.skillLine)
            end
            list[#list + 1] = { name = name, icon = ok and icon or nil }
        end
    end
    table.sort(list, function(a, b) return a.name < b.name end)
    return list
end

-- Opens the profession window on the item's recipe. Returns false if no recipe for it is known at all.
-- Recipes are saved account-wide, so it may be another character's: then it only says so.
function ns.OpenCraft(itemID)
    local found, best, bestLearned = false, nil, false
    for recipeID, recipe in pairs(itemID and BigLedgerDB.recipes or {}) do
        if recipe.item == itemID then
            found = true
            local ok, mine = pcall(C_TradeSkillUI.IsRecipeProfessionLearned, recipeID)
            if ok and mine then
                local ok2, info = pcall(C_TradeSkillUI.GetRecipeInfo, recipeID)
                local known = ok2 and info and info.learned or false
                if not best or (known and not bestLearned) then best, bestLearned = recipeID, known end
            end
        end
    end
    if best then
        local ok, err = pcall(C_TradeSkillUI.OpenRecipe, best)
        ns.Debug("open recipe", best, "learned", bestLearned, ok and "" or err)
    elseif found then
        ns.Print("this character doesn't have the profession to craft that.")
    end
    return found
end

-------------------------------------------------------------------------------
-- Tracking crafts
-------------------------------------------------------------------------------
-- Saved per character in char.crafts, oldest first: { time, last, recipeID, itemID, crafts, made }.
-- A craft is the recipe's own spell (recipe IDs are spell IDs) being cast. The game then reports what it
-- made, bonus items included: once, or twice when the items land in two stacks.

local function CraftRecipe(spellID)
    if issecretvalue and issecretvalue(spellID) then return end
    return ns.char and spellID and BigLedgerDB.recipes and BigLedgerDB.recipes[spellID]
end

local function AddCraft(recipeID)
    local recipe = CraftRecipe(recipeID)
    if not recipe then return end
    local crafts = ns.char.crafts or {}
    ns.char.crafts = crafts
    local now, r = time(), crafts[#crafts]
    if not (r and r.recipeID == recipeID and now - (r.last or r.time) <= MERGE_WINDOW
        and date("%Y%j", r.time) == date("%Y%j", now)) then
        r = { time = now, recipeID = recipeID, itemID = recipe.item, crafts = 0, made = 0 }
        crafts[#crafts + 1] = r
    end
    r.last = now
    r.crafts = r.crafts + 1
    yields = nil
end

local function AddCraftResult(data)
    local r = ns.char and ns.char.crafts and ns.char.crafts[#ns.char.crafts]
    if not (r and type(data) == "table" and data.quantity) then return end
    if issecretvalue and (issecretvalue(data.itemID) or issecretvalue(data.quantity)) then return end
    if data.itemID ~= r.itemID or time() - r.last > CRAFT_GRACE then
        ns.Debug("craft result without a craft", data.itemID, "x" .. data.quantity)
        return
    end
    r.made = r.made + data.quantity
    yields = nil
    ns.Debug("craft", r.recipeID, "item", r.itemID, "x" .. data.quantity, "crafts", r.crafts, "made", r.made)
    if ns.RefreshWindow then ns.RefreshWindow() end
end

-- [itemID] = { crafts, made, last = time of the latest craft } from since up to till (nil: now). chars: a table of
-- characters ([key] = data), true for all on the same auction house, or nil for this character.
function ns.CraftTotals(since, till, chars)
    local totals = {}
    for _, char in pairs(type(chars) == "table" and chars or chars and ns.EconomyCharacters() or { ns.char }) do
        for _, c in ipairs(char.crafts or {}) do
            if ns.InRange(c.time, since, till) then
                local t = totals[c.itemID] or { crafts = 0, made = 0, last = 0 }
                t.crafts, t.made = t.crafts + c.crafts, t.made + c.made
                t.last = max(t.last, c.last or c.time)
                totals[c.itemID] = t
            end
        end
    end
    return totals
end

-------------------------------------------------------------------------------
-- Events
-------------------------------------------------------------------------------

local craftHandlers = {
    UNIT_SPELLCAST_SUCCEEDED = function(_, _, spellID) AddCraft(spellID) end,
    TRADE_SKILL_ITEM_CRAFTED_RESULT = AddCraftResult,
}

local frame = CreateFrame("Frame")
frame:SetScript("OnEvent", function(_, event, ...)
    local handler = craftHandlers[event]
    if not handler then
        LearnSoon()
        return
    end
    local ok, err = pcall(handler, ...)
    if not ok then ns.Debug("error in", event, err) end
end)
for event in pairs(craftHandlers) do
    if event:find("^UNIT_") then
        pcall(frame.RegisterUnitEvent, frame, event, "player")
    else
        pcall(frame.RegisterEvent, frame, event)
    end
end
for _, event in ipairs({ "TRADE_SKILL_SHOW", "TRADE_SKILL_LIST_UPDATE", "NEW_RECIPE_LEARNED" }) do
    pcall(frame.RegisterEvent, frame, event)
end
