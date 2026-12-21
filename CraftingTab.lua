-- The Crafting tab: every item with a known recipe, with its crafting cost, average sale and margin in
-- the selected period. Clicking one opens its recipe page: the ingredients, and the same totals for the
-- last 30 days. Loaded after LedgerWindow.lua, which shows the tab and shares its helpers in ns.ui.

local _, ns = ...
local ui = ns.ui

local CraftingTab = {}
ns.CraftingTab = CraftingTab

local APPROX = "|cffa0a0a0~|r"    -- before amounts that use scanned prices
local QUESTION_NAME = "item %d"  -- until the item's name is loaded

-- x offset inside the row, width, justification, sort key (as in LedgerWindow.lua)
local COLUMNS = {
    { text = "Item", x = 0, width = 160, justify = "LEFT", sort = "item", icon = true },
    { text = "Crafted", x = 162, width = 58, justify = "RIGHT", sort = "made" },
    { text = "Unit cost", x = 222, width = 98, justify = "RIGHT", sort = "cost" },
    { text = "Avg net sale", x = 322, width = 98, justify = "RIGHT", sort = "sale" },
    { text = "Margin", x = 422, width = 100, justify = "RIGHT", sort = "margin" },
    { text = "Markup", x = 524, width = 56, justify = "RIGHT", sort = "percent" },  -- margin / cost
    { text = "Sold", x = 582, width = 42, justify = "RIGHT", sort = "sold" },
    { text = "Net sales", x = 626, width = 118, justify = "RIGHT", sort = "sales" },
    { text = "Sold %", x = 746, width = 60, justify = "RIGHT", sort = "rate" },  -- sell-through
}

-- The totals row: sums for the period, so not in the list's columns, which are per item.
local TOTAL_COLUMNS = {
    { x = 6, width = 120, justify = "LEFT" },
    { x = 130, width = 245, justify = "LEFT" },
    { x = 380, width = 200, justify = "LEFT" },
    { x = 585, width = 220, justify = "RIGHT" },
}

-- The recipe page. The texts of Total and Last 30 days are set on refresh.
local RECIPE_COLUMNS = {
    { text = "Ingredient", x = 0, width = 215, justify = "LEFT", icon = true },
    { text = "Count", x = 220, width = 45, justify = "RIGHT" },
    { text = "Each", x = 270, width = 115, justify = "RIGHT" },
    { text = "", x = 390, width = 155, justify = "RIGHT" },
    { text = "Price from", x = 560, width = 85, justify = "LEFT" },
    { text = "", x = 645, width = 160, justify = "RIGHT" },
}

local page, list, recipePage
local headerButtons, rows, recipeHeaders, recipeRows = {}, {}, {}, {}
local open  -- item ID of the recipe page, or nil for the list
local profession, professionButton  -- the filter: a profession's name, or nil for all; not saved

local function Sort()
    local s = ui.Settings()
    s.craftSort = s.craftSort or "recent"
    if s.craftDesc == nil then s.craftDesc = true end
    return s
end

local function NameAndLink(itemID)
    local name, link = ns.ItemInfo(itemID)
    return name or format(QUESTION_NAME, itemID), link
end

-------------------------------------------------------------------------------
-- Data
-------------------------------------------------------------------------------

-- [itemID] = group of that item's entries from since up to till (nil: now), for the items in wanted.
local function ItemGroups(since, till, wanted)
    local groups = {}
    for _, e in ipairs(ui.SourceEntries()) do
        if ns.InRange(e.time, since, till) and not e.junk then
            local id = e.itemID or ns.ItemIDFromLink(e.link) or ns.ItemIDForName(ns.EntryName(e))
            if id and wanted[id] then
                groups[id] = groups[id] or ui.NewGroup(ns.EntryName(e) or "?", ns.EntryName(e) or "?")
                ui.AddToGroup(groups[id], e)
            end
        end
    end
    return groups
end

-- An item's numbers. Without sales or with an ingredient without a price there's no margin.
-- made: { crafts, made } from ns.CraftTotals, or nil.
local function Numbers(itemID, g, craft, made)
    local n = { group = g, craft = craft, sold = g.sold, crafts = made and made.crafts or 0, made = made and made.made or 0 }
    if craft.unknown == 0 then n.used = craft.total * n.crafts end  -- ingredients
    if craft.unknown == 0 then n.cost = craft.unit end
    if g.sold > 0 then  -- at the auction house, to vendors and in trades
        n.sales = g.earned  -- total, after the cut
        n.sale = n.sales / g.sold
    end
    -- With scanned prices on, or nothing sold in this time: what the scanned price would bring.
    if not n.sale or ns.UseScannedCosts() then
        local estimate = ns.ScannedSale(itemID)
        if estimate then n.sale, n.marketSale = estimate, true end
    end
    if n.cost and n.sale then
        n.margin = n.sale - n.cost
        if n.sales then n.profit = n.sales - n.cost * g.sold end
        if n.cost > 0 then n.percent = n.margin / n.cost * 100 end
    end
    n.rate = ui.SellThrough(g.listedSold, g.cancelled, g.expired)
    return n
end

-- The craftable items as entries, for the filters. Without a time, so they're in any period.
function CraftingTab.Items()
    local items = {}
    for itemID in pairs(ns.CraftedItems(profession)) do
        items[#items + 1] = { itemID = itemID }
    end
    return items
end

-- For an item with a tracked craft at any time: whether it was crafted, listed or sold in the period.
-- Sales alone don't count, since the item may have been looted.
local function IsActive(g, made)
    return made ~= nil or (g ~= nil and g.sold + g.listed + g.cancelled + g.expired > 0)
end

local function BuildList(since, till)
    local ever = ns.CraftTotals(0, nil, ui.ShownCharacters())
    local craftedOnly = ui.Settings().craftedOnly
    local crafted = ns.CraftedItems(profession)
    local groups = ItemGroups(since, till, crafted)
    local prices = ns.PurchasePrices(since, till)
    local made = ns.CraftTotals(since, till, ui.ShownCharacters())
    local result = {}
    for itemID in pairs(crafted) do
        local craft = (not craftedOnly or (ever[itemID] and IsActive(groups[itemID], made[itemID])))
            and ui.MatchesFilter({ itemID = itemID }) and ns.CraftCost(itemID, since, till, prices)
        if craft then
            local name, link = NameAndLink(itemID)
            local n = Numbers(itemID, groups[itemID] or ui.NewGroup(name, name), craft, made[itemID])
            n.itemID, n.name, n.link, n.item = itemID, name, link, name:lower()
            n.recent = ever[itemID] and ever[itemID].last  -- at any time, not only in the period
            result[#result + 1] = n
        end
    end
    return result
end

-- Items without a value for the column go last, whichever way it's sorted.
local function SortList(items, key, desc)
    table.sort(items, function(a, b)
        local va, vb = a[key], b[key]
        if va ~= vb then
            if va == nil then return false end
            if vb == nil then return true end
            if desc then return va > vb end
            return va < vb
        end
        if a.item ~= b.item then return a.item < b.item end
        return a.itemID < b.itemID
    end)
end
ui.SortList = SortList  -- for DisenchantingTab.lua

-------------------------------------------------------------------------------
-- List
-------------------------------------------------------------------------------

local function PercentText(value)
    return value and format("%d%%", floor(value + 0.5)) or ui.DASH
end

local function SaleText(n)
    return n.sale and ((n.marketSale and APPROX or "") .. ns.Money(n.sale)) or ui.DASH
end

local function MarginText(n)
    return n.margin and (((n.marketSale or n.craft.market) and APPROX or "") .. ui.SignedMoney(n.margin)) or ui.DASH
end

-- Opens the item's recipe page, or the list for nil; the ledger tab follows.
local function OpenRecipePage(itemID)
    open = itemID
    GameTooltip:Hide()
    recipePage.scroll:SetVerticalScroll(0)
    ui.OnCraftingItem(itemID)
    ns.RefreshWindow()
end

local function CreateRow(i)
    local row = ui.CreateRowFrame(list.content, i)
    row.icon = row:CreateTexture(nil, "ARTWORK")
    row.icon:SetSize(ui.ICON_SIZE, ui.ICON_SIZE)
    row.icon:SetPoint("LEFT", 2, 0)
    row.cells = ui.CreateCells(row, COLUMNS)
    row:SetScript("OnEnter", function(self)
        local n = self.item
        if not n then return end
        self.windows = ui.CraftWindows(n.group, n.itemID, ui.CurrentPeriod())
        ui.ShowCraftTooltip(self)
    end)
    row:SetScript("OnLeave", GameTooltip_Hide)
    row:SetScript("OnClick", function(self)
        local n = self.item
        if not n then return end
        if IsModifiedClick("CHATLINK") then
            ui.LinkInChat(n.link)
        elseif IsControlKeyDown() then
            ns.OpenCraft(n.itemID)
        else
            OpenRecipePage(n.itemID)
        end
    end)
    rows[i] = row
    return row
end

-- The totals row, over the listed items. Returns a note about what's missing from it, or nil.
local function UpdateTotals(items)
    local made, used, sales, profit, missing = 0, 0, 0, 0, 0
    for _, n in ipairs(items) do
        made = made + n.made
        used = used + (n.used or 0)
        sales = sales + n.group.earned
        profit = profit + (n.profit or 0)
        if not n.cost and (n.crafts > 0 or n.sold > 0) then missing = missing + 1 end
    end
    local function Label(text) return "|cffffd100" .. text .. "|r  " end
    local cells = list.totals.cells
    cells[1]:SetText(Label("Crafted") .. made)
    cells[2]:SetText(Label("Ingredients used") .. ns.Money(used))
    cells[3]:SetText(Label("Net sales") .. ns.Money(sales))
    cells[4]:SetText(Label("Gross profit (est.)") .. ui.SignedMoney(profit))
    if missing > 0 then return format("%d without a known cost, not in ingredients or profit", missing) end
end

local function RefreshList()
    local s = Sort()
    professionButton.label:SetText(profession or "All professions")
    local items = BuildList(ui.PeriodRange(ui.CurrentPeriod()))
    SortList(items, s.craftSort, s.craftDesc)
    for _, h in ipairs(headerButtons) do
        local arrow = h.sort == s.craftSort and (s.craftDesc and " |cffffd100v|r" or " |cffffd100^|r") or ""
        local text = h.sort == "sale" and ns.UseScannedCosts() and "Est. net sale" or h.text
        h.label:SetText(text .. arrow)
    end
    for i, n in ipairs(items) do
        local row = rows[i] or CreateRow(i)
        local cells = row.cells
        row.item = n
        row.icon:SetTexture(ui.Icon(n))
        cells[1]:SetText(n.link or n.name)
        cells[2]:SetText(ui.CountText(n.made))
        cells[3]:SetText(n.cost and ((n.craft.market and APPROX or "") .. ns.Money(n.cost)) or format("|cffa0a0a0%d unknown|r", n.craft.unknown))
        cells[4]:SetText(SaleText(n))
        cells[5]:SetText(MarginText(n))
        cells[6]:SetText(PercentText(n.percent))
        cells[7]:SetText(ui.CountText(n.sold))
        cells[8]:SetText(n.sales and ns.Money(n.sales) or ui.DASH)
        cells[9]:SetText(PercentText(n.rate))
        row:Show()
    end
    for i = #items + 1, #rows do
        rows[i]:Hide()
        rows[i].item = nil
    end
    list.content:SetHeight(max(1, #items * ui.ROW_HEIGHT))

    local empty
    if #items == 0 then
        if not next(ns.CraftedItems()) then
            empty = "No recipes yet. They're added when you open a profession window."
        else
            local filtered = profession or ui.HasCategory() or ui.SearchText() ~= ""
            empty = s.craftedOnly and not filtered and "No crafted items in this period."
                or "Nothing matches the filter."
        end
    end
    local note = UpdateTotals(items)
    local approx
    for _, n in ipairs(items) do approx = approx or n.marketSale or n.craft.market end
    return empty, format("%d %s %s", #items, s.craftedOnly and "crafted" or "craftable", #items == 1 and "item" or "items")
        .. (note and ("    " .. note) or "")
        .. (approx and ("    " .. ns.ScannedNote()) or "")
end

-------------------------------------------------------------------------------
-- Recipe page
-------------------------------------------------------------------------------

local function CreateRecipeRow(i)
    local row = ui.CreateRowFrame(recipePage.content, i)
    row.icon = row:CreateTexture(nil, "ARTWORK")
    row.icon:SetSize(ui.ICON_SIZE, ui.ICON_SIZE)
    row.icon:SetPoint("LEFT", 2, 0)
    row.cells = ui.CreateCells(row, RECIPE_COLUMNS)
    row:SetScript("OnEnter", function(self)
        if not self.itemID then return end
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:SetItemByID(self.itemID)
        GameTooltip:Show()
    end)
    row:SetScript("OnLeave", GameTooltip_Hide)
    row:SetScript("OnClick", function(self)
        if not self.itemID then return end
        if IsModifiedClick("CHATLINK") then
            ui.LinkInChat(select(2, ns.ItemInfo(self.itemID)))
        elseif IsControlKeyDown() then
            ns.OpenCraft(self.itemID)
        else
            ui.OpenIngredient(self.itemID, open)
        end
    end)
    recipeRows[i] = row
    return row
end

local function PriceSource(part)
    if not part.unit then return "|cffa0a0a0no price|r" end
    return "|cffa0a0a0" .. (part.crafted and "crafted" or part.vendor and "vendor" or part.older and "older price"
        or part.later and "later price"
        or part.market and ns.PriceSourceName()
        or "bought") .. "|r"
end

local function PartTotal(part)
    return part and part.unit and ns.Money(part.unit * part.count) or ui.DASH
end

local function RefreshRecipe()
    local period = ui.CurrentPeriod()
    local since, till = ui.PeriodRange(period)
    local since30 = time() - ui.CRAFT_DAYS * 86400
    local craft = ns.CraftCost(open, since, till)
    if not craft then  -- the recipe is gone
        open = nil
        ns.RefreshWindow()
        return
    end
    local craft30 = ns.CraftCost(open, since30, nil, nil, craft.recipeID)
    local name, link = NameAndLink(open)
    local wanted = { [open] = true }
    local chars = ui.ShownCharacters()
    local now = Numbers(open, ItemGroups(since, till, wanted)[open] or ui.NewGroup(name, name), craft,
        ns.CraftTotals(since, till, chars)[open])
    local last = Numbers(open, ItemGroups(since30, nil, wanted)[open] or ui.NewGroup(name, name), craft30,
        ns.CraftTotals(since30, nil, chars)[open])

    recipePage.icon:SetTexture(ui.Icon({ itemID = open }))
    recipePage.title:SetText(link or name)
    recipeHeaders[4]:SetText(ui.PeriodLabel(period))
    recipeHeaders[6]:SetText(format("Last %d days", ui.CRAFT_DAYS))

    local count = 0
    local function AddRow(itemID, ...)
        count = count + 1
        local row = recipeRows[count] or CreateRecipeRow(count)
        row.itemID = itemID
        row.icon:SetShown(itemID ~= nil)
        if itemID then row.icon:SetTexture(ui.Icon({ itemID = itemID })) end
        for c = 1, #RECIPE_COLUMNS do row.cells[c]:SetText((select(c, ...)) or "") end
        row:Show()
    end
    local function AddSummary(label, value, value30, source)
        AddRow(nil, "|cffffd100" .. label .. "|r", "", "", value,
            source and ("|cffa0a0a0" .. source .. "|r") or "", value30)
    end

    for i, part in ipairs(craft.parts) do
        local partName, partLink = NameAndLink(part.itemID)
        AddRow(part.itemID, partLink or partName, tostring(part.count), part.unit and ns.Money(part.unit) or ui.DASH,
            PartTotal(part), PriceSource(part), PartTotal(craft30.parts[i]))
    end
    AddRow(nil)
    local function Cost(copper, c) return (c.market and APPROX or "") .. ui.CostText(copper, c) end
    AddSummary("One craft", Cost(craft.total, craft), Cost(craft30.total, craft30))
    if craft.max > 1 or craft.measured or craft30.measured then
        AddSummary("Yield", ui.MakesText(craft), ui.MakesText(craft30))
        AddSummary("Unit cost", Cost(craft.unit, craft), Cost(craft30.unit, craft30))
    end
    -- The auction price that only pays back the unit cost.
    local function BreakEven(n)
        return n.cost and ((n.craft.market and APPROX or "") .. ns.Money(ns.BreakEven(n.cost))) or ui.DASH
    end
    AddSummary("Break-even price", BreakEven(now), BreakEven(last))
    -- "Price from" names the period's source; a ~ marks a scanned price in either column.
    AddSummary(ns.UseScannedCosts() and "Estimated net sale" or "Average net sale", SaleText(now), SaleText(last),
        now.marketSale and ns.PriceSourceName() or now.sale and "your sales" or nil)
    AddSummary("Unit margin", MarginText(now), MarginText(last))
    AddSummary("Markup", PercentText(now.percent), PercentText(last.percent))
    AddRow(nil)
    local function Crafted(n)
        return n.crafts > 0 and format("%d  |cffa0a0a0(%d crafts)|r", n.made, n.crafts) or ui.DASH
    end
    local function Used(n) return n.crafts > 0 and n.used and ns.Money(n.used) or ui.DASH end
    local function Profit(n) return n.profit and ui.SignedMoney(n.profit) or ui.DASH end
    AddSummary("Crafted", Crafted(now), Crafted(last))
    AddSummary("Ingredients used", Used(now), Used(last))
    local function Sold(n)
        if n.sold == 0 then return ui.DASH end
        local vendor = n.sold - n.group.ahSold
        return n.sold .. (vendor > 0 and format("  |cffa0a0a0(%d to vendors)|r", vendor) or "")
    end
    local function Sales(n) return n.sales and ns.Money(n.sales) or ui.DASH end
    AddRow(nil)
    -- Every sale, whether or not BigLedger saw the item being crafted, at the estimated cost each.
    local function SoldCost(n) return n.profit and ui.SignedMoney(n.profit - n.sales) or ui.DASH end
    AddSummary("Sold", Sold(now), Sold(last))
    AddSummary("Net sales", Sales(now), Sales(last))
    AddSummary("Cost of goods sold", SoldCost(now), SoldCost(last))
    AddSummary("Gross profit (est.)", Profit(now), Profit(last))

    for i = count + 1, #recipeRows do
        recipeRows[i]:Hide()
        recipeRows[i].itemID = nil
    end
    recipePage.content:SetHeight(count * ui.ROW_HEIGHT)
    return nil, ui.StatsText(now.group, true)
end

-------------------------------------------------------------------------------
-- Frames
-------------------------------------------------------------------------------

local function CreatePage(parent)
    local f = CreateFrame("Frame", nil, parent)
    f:SetAllPoints(parent)
    return f
end

local function ShowProfessionMenu()
    local options = { { text = "All professions" } }
    for _, p in ipairs(ns.Professions()) do
        options[#options + 1] = { text = p.name, name = p.name, icon = p.icon and { texture = p.icon } }
    end
    ui.ShowMenu(professionButton, 150, options, function(option) return option.name == profession end,
        function(option) profession = option.name end)
end

-- categoryButton: the category filter's, which the profession filter is beside.
local function CreateList(headerY, categoryButton)
    list = CreatePage(page)
    professionButton = ui.CreateMenuButton(130, 6, ShowProfessionMenu, list)
    professionButton:SetPoint("LEFT", categoryButton, "RIGHT", 10, 0)
    for _, col in ipairs(COLUMNS) do
        local h = CreateFrame("Button", nil, list)
        h:SetSize(col.width, 18)
        h:SetPoint("TOPLEFT", 14 + col.x, headerY)
        h.label = h:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        h.label:SetAllPoints()
        h.label:SetJustifyH(col.justify)
        h.label:SetWordWrap(false)
        h.text, h.sort = col.text, col.sort
        h:SetScript("OnClick", function()
            local s = Sort()
            -- By default the item crafted last is on top.
            s.craftSort, s.craftDesc = ui.NextSorting(s.craftSort, s.craftDesc, col.sort, col.sort ~= "item",
                "recent", true)
            ns.RefreshWindow()
        end)
        headerButtons[#headerButtons + 1] = h
    end
    list.scroll, list.content = ui.CreateScrollList(headerY, list)
    list.totals = ui.CreateTotals(TOTAL_COLUMNS, list)
end

local function CreateRecipePage(barX, barY, headerY)
    recipePage = CreatePage(page)
    local bar = CreateFrame("Frame", nil, recipePage)
    bar:SetPoint("TOPLEFT", barX, barY)
    bar:SetSize(ui.WIDTH - 12 - barX, 24)

    local back = CreateFrame("Button", nil, bar, "UIPanelButtonTemplate")
    back:SetSize(72, 22)
    back:SetPoint("LEFT")
    back:SetText("Back")
    back:SetScript("OnClick", function() OpenRecipePage(nil) end)
    recipePage.icon = bar:CreateTexture(nil, "ARTWORK")
    recipePage.icon:SetSize(22, 22)
    recipePage.icon:SetPoint("LEFT", back, "RIGHT", 12, 0)
    recipePage.title = bar:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    recipePage.title:SetPoint("LEFT", recipePage.icon, "RIGHT", 6, 0)
    ui.CreateItemButton(bar, recipePage.icon, recipePage.title, function()
        return open, open and select(2, ns.ItemInfo(open))
    end)

    local craftButton = CreateFrame("Button", nil, bar, "UIPanelButtonTemplate")
    craftButton:SetSize(130, 22)
    craftButton:SetPoint("RIGHT", -8, 0)
    craftButton:SetText("Open profession")
    craftButton:SetScript("OnClick", function() ns.OpenCraft(open) end)

    for c, col in ipairs(RECIPE_COLUMNS) do
        local label = recipePage:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        label:SetPoint("TOPLEFT", 12 + col.x, headerY - 2)
        label:SetWidth(col.width)
        label:SetJustifyH(col.justify)
        label:SetWordWrap(false)
        label:SetText(col.text)
        recipeHeaders[c] = label
    end
    recipePage.scroll, recipePage.content = ui.CreateScrollList(headerY, recipePage)
end

function CraftingTab.Create(frame, barX, barY, headerY, categoryButton)
    page = CreatePage(frame)
    CreateList(headerY, categoryButton)
    CreateRecipePage(barX, barY, headerY)
    page:Hide()
end

function CraftingTab.SetShown(shown)
    page:SetShown(shown)
end

-- Whether a recipe page is open, which has no filters.
function CraftingTab.InRecipe()
    return open ~= nil
end

-- Points the tab at the item's recipe page, else at that of fallback (may be nil), else at the list.
-- Doesn't refresh.
function CraftingTab.ShowItem(itemID, fallback)
    local crafted = ns.CraftedItems()
    local item = itemID and crafted[itemID] and itemID or fallback and crafted[fallback] and fallback or nil
    if item == open then return end  -- keeps its scroll position
    open = item
    recipePage.scroll:SetVerticalScroll(0)
end

function CraftingTab.Reset()
    open = nil
end

function CraftingTab.ScrollToTop()
    list.scroll:SetVerticalScroll(0)
end

-- Returns the text for an empty list (or nil) and the line at the bottom of the window.
function CraftingTab.Refresh()
    list:SetShown(not open)
    recipePage:SetShown(open ~= nil)
    if open then return RefreshRecipe() end
    return RefreshList()
end
