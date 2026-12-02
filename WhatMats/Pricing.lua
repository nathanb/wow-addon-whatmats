local ADDON, ns = ...

local AH_CUTS = { [0] = true, [0.05] = true, [0.15] = true }

-- Auctionator is optional; every lookup goes through this.
local function AuctionatorAPI()
  local a = _G.Auctionator
  return a and a.API and a.API.v1
end

-- src is "ah" or "vendor"; each keeps its own last purchase.
local function Record(itemID, copper, src)
  local bought = ns.prices.bought
  bought[itemID] = bought[itemID] or {}
  bought[itemID][src] = { copper = copper, time = time() }
  ns.RefreshWindow()
end

-- Auctionator's scan or our lowest listing seen on the AH, whichever is newer.
-- Auctionator reports age only in whole days (nil past 21), so a same-day tie goes to ours.
local function MarketPrice(api, itemID)
  local seen = ns.prices.seen[itemID]
  local scan = api and api.GetAuctionPriceByItemID(ADDON, itemID)
  if scan then
    local age = api.GetAuctionAgeByItemID(ADDON, itemID)
    local seenAge = seen and math.floor((time() - seen.time) / 86400)
    if not seen or (age and age < seenAge) then return scan, "auctionator", age end
  end
  if seen then return seen.copper, "seen", nil, seen.time end
end

-- Returns copper per unit, source, Auctionator's days-since-seen (nil past 21),
-- and when we recorded it ourselves.
-- Sources: "manual", "vendor"/"ah" (last purchases), "vendor-list" (merchant
-- listing when last visited), "auctionator-vendor", "auctionator",
-- "seen" (lowest listing when we last viewed it on the AH).
-- Any known vendor price wins over AH prices, so vendor items cost what a vendor charges.
function ns.UnitPrice(itemID)
  local db = ns.prices
  local manual = db.cost[itemID]
  if manual then return manual, "manual" end
  local bought = db.bought[itemID] or {}
  if bought.vendor then return bought.vendor.copper, "vendor", nil, bought.vendor.time end
  local listed = db.vendor[itemID]
  if listed then return listed.copper, "vendor-list", nil, listed.time end
  local api = AuctionatorAPI()
  local atrVendor = api and api.GetVendorPriceByItemID(ADDON, itemID)
  if atrVendor then return atrVendor, "auctionator-vendor" end
  if bought.ah then return bought.ah.copper, "ah", nil, bought.ah.time end
  return MarketPrice(api, itemID)
end

function ns.SalePrice(itemID)
  local manual = ns.prices.sale[itemID]
  if manual then return manual, "manual" end
  return MarketPrice(AuctionatorAPI(), itemID)
end

-- Net and ratio use market cost (every material at its price) so they don't
-- move as crafting uses up inventory. Cash cost prices only what bags + bank
-- can't cover. Self-sourced materials count toward neither.
function ns.Profit(hit, count, totals)
  local outputID = hit.recipe.outputItemID
  local p = { outputID = outputID, made = count * hit.recipe.made, lines = {}, cash = 0, market = 0 }
  p.sale, p.saleSrc, p.saleAge, p.saleTime = ns.SalePrice(outputID)
  p.missing = p.sale == nil
  if p.sale then
    p.revenue = p.sale * p.made * (1 - ns.AHCut())
  end

  for _, l in ipairs(totals) do
    local line = { itemID = l.itemID, n = l.n, self = ns.prices.self[l.itemID] == true }
    line.short = math.max(l.n - C_Item.GetItemCount(l.itemID, true, false, true, true), 0)
    line.unit, line.src, line.age, line.time = ns.UnitPrice(l.itemID)
    if not line.self and l.n > 0 then
      if line.unit then
        line.market = line.unit * l.n
        line.cash = line.unit * line.short
        p.market = p.market + line.market
        p.cash = p.cash + line.cash
      else
        p.missing = true
      end
    end
    p.lines[l.itemID] = line
  end

  if p.revenue then
    p.net = p.revenue - p.market
    if p.market > 0 then p.ratio = p.revenue / p.market end
  end
  return p
end

local UNITS = {
  silver = { copper = 100, suffix = "s", decimals = 2 },
  -- Four decimals keeps copper precision; trailing zeros past two are trimmed.
  gold = { copper = 10000, suffix = "g", decimals = 4 },
}

local function Unit()
  return UNITS[WhatMatsPriceDB.unit] or UNITS.silver
end

function ns.UnitName()
  return UNITS[WhatMatsPriceDB.unit] and WhatMatsPriceDB.unit or "silver"
end

function ns.AHCut()
  return AH_CUTS[WhatMatsPriceDB.auctionCut] and WhatMatsPriceDB.auctionCut or 0.05
end

-- Number in the chosen unit, without suffix.
function ns.FormatAmount(copper)
  local u = Unit()
  local text = string.format("%." .. u.decimals .. "f", copper / u.copper)
  return (text:gsub("(%.%d%d%d-)0+$", "%1"))
end

function ns.FormatMoney(copper)
  return ns.FormatAmount(copper) .. Unit().suffix
end

function ns.ParseMoney(text)
  local amount = tonumber(text)
  if amount and amount >= 0 then return math.floor(amount * Unit().copper + 0.5) end
end

-- Item auctions are bought on PlaceBid and confirmed by AUCTION_HOUSE_PURCHASE_COMPLETED.
-- Only buyouts count; bids won later arrive by mail and aren't tracked.
local pendingAuctions = {}
-- Commodities: StartCommoditiesPurchase, then COMMODITY_PRICE_UPDATED quotes the
-- total, then COMMODITY_PURCHASE_SUCCEEDED.
local pendingCommodity

local function HookAuctionHouse()
  if not (C_AuctionHouse and C_AuctionHouse.PlaceBid) then return end
  hooksecurefunc(C_AuctionHouse, "PlaceBid", function(auctionID, amount)
    local info = C_AuctionHouse.GetAuctionInfoByID(auctionID)
    if info and info.buyoutAmount and amount >= info.buyoutAmount then
      pendingAuctions[auctionID] = { itemID = info.itemKey.itemID, copper = info.buyoutAmount }
    end
  end)
  hooksecurefunc(C_AuctionHouse, "StartCommoditiesPurchase", function(itemID, quantity)
    pendingCommodity = { itemID = itemID, quantity = quantity }
  end)
end

-- Copper per unit for a gold-only merchant slot, or nil.
function ns.MerchantUnitPrice(index)
  local info = C_MerchantFrame.GetItemInfo(index)
  if not info or info.hasExtendedCost or not info.price or info.price <= 0 then return end
  return info.price / math.max(info.stackCount or 1, 1)
end

-- The hook runs when the purchase is requested, so a buy that then fails
-- (full bags, too little gold) is still recorded.
local function HookMerchant()
  hooksecurefunc("BuyMerchantItem", function(index)
    local itemID = GetMerchantItemID(index)
    local copper = ns.MerchantUnitPrice(index)
    if itemID and copper and GetMerchantItemCostInfo(index) == 0 then
      Record(itemID, copper, "vendor")
    end
  end)
end

-- Search results page in over several events; each recomputes the low from
-- everything loaded so far. Our own listings are skipped. No listings keeps the old price.
local function RecordSeen(itemID, copper)
  if not copper then return end
  ns.prices.seen[itemID] = { copper = copper, time = time() }
  ns.RefreshWindow()
end

-- Browse rows carry each item's lowest unit price but can't exclude our own
-- listings, so rows containing ours are left for the item drill-down to record.
local function RecordBrowse(results)
  local any = false
  for _, r in ipairs(results or {}) do
    if not r.containsOwnerItem and r.minPrice and r.minPrice > 0 then
      ns.prices.seen[r.itemKey.itemID] = { copper = r.minPrice, time = time() }
      any = true
    end
  end
  if any then ns.RefreshWindow() end
end

local function LowestCommodity(itemID)
  local low
  for i = 1, C_AuctionHouse.GetNumCommoditySearchResults(itemID) do
    local r = C_AuctionHouse.GetCommoditySearchResultInfo(itemID, i)
    if r and r.numOwnerItems < r.quantity and (not low or r.unitPrice < low) then
      low = r.unitPrice
    end
  end
  return low
end

-- buyoutAmount is treated as per unit, as Blizzard's sell frame does when it
-- copies a result's buyout into its price input.
local function LowestItem(itemKey)
  local low
  for i = 1, C_AuctionHouse.GetNumItemSearchResults(itemKey) do
    local r = C_AuctionHouse.GetItemSearchResultInfo(itemKey, i)
    if r and r.buyoutAmount and not r.containsOwnerItem and (not low or r.buyoutAmount < low) then
      low = r.buyoutAmount
    end
  end
  return low
end

local events = CreateFrame("Frame")
events:SetScript("OnEvent", function(_, event, arg1, arg2)
  if event == "AUCTION_HOUSE_BROWSE_RESULTS_UPDATED" then
    RecordBrowse(C_AuctionHouse.GetBrowseResults())
  elseif event == "AUCTION_HOUSE_BROWSE_RESULTS_ADDED" then
    RecordBrowse(arg1)
  elseif event == "COMMODITY_SEARCH_RESULTS_UPDATED" then
    RecordSeen(arg1, LowestCommodity(arg1))
  elseif event == "ITEM_SEARCH_RESULTS_UPDATED" then
    RecordSeen(arg1.itemID, LowestItem(arg1))
  elseif event == "AUCTION_HOUSE_PURCHASE_COMPLETED" then
    local bought = pendingAuctions[arg1]
    pendingAuctions[arg1] = nil
    if bought then Record(bought.itemID, bought.copper, "ah") end
  elseif event == "COMMODITY_PRICE_UPDATED" then
    if pendingCommodity then pendingCommodity.total = arg2 end
  elseif event == "COMMODITY_PURCHASE_SUCCEEDED" then
    local c = pendingCommodity
    pendingCommodity = nil
    if c and c.total and c.quantity > 0 then Record(c.itemID, c.total / c.quantity, "ah") end
  elseif event == "COMMODITY_PURCHASE_FAILED" then
    pendingCommodity = nil
  end
end)

function ns.InitPricing()
  HookAuctionHouse()
  HookMerchant()
  for _, e in ipairs({ "AUCTION_HOUSE_BROWSE_RESULTS_UPDATED", "AUCTION_HOUSE_BROWSE_RESULTS_ADDED",
    "COMMODITY_SEARCH_RESULTS_UPDATED", "ITEM_SEARCH_RESULTS_UPDATED",
    "AUCTION_HOUSE_PURCHASE_COMPLETED", "COMMODITY_PRICE_UPDATED",
    "COMMODITY_PURCHASE_SUCCEEDED", "COMMODITY_PURCHASE_FAILED" }) do
    events:RegisterEvent(e)
  end
  -- RegisterForDBUpdate lives in Auctionator's AH-specific code, which may not load on every client.
  local api = AuctionatorAPI()
  if api and api.RegisterForDBUpdate then
    api.RegisterForDBUpdate(ADDON, ns.RefreshWindow)
  end
end
