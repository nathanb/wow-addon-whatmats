local ADDON, ns = ...
local BASIC = Enum.CraftingReagentType.Basic

function ns.Print(msg)
  print("|cff33ff99" .. ADDON .. "|r: " .. msg)
end
local Print = ns.Print

function ns.ItemText(itemID)
  local _, link = C_Item.GetItemInfo(itemID)
  return link or C_Item.GetItemNameByID(itemID) or ("item:" .. itemID)
end

local function ScanProfession()
  if not C_TradeSkillUI.IsTradeSkillReady() then return end
  if C_TradeSkillUI.IsTradeSkillLinked() or C_TradeSkillUI.IsTradeSkillGuild() or C_TradeSkillUI.IsNPCCrafting() then return end

  local prof = C_TradeSkillUI.GetBaseProfessionInfo()
  if not prof or not prof.professionName then return end

  local ids = C_TradeSkillUI.GetAllRecipeIDs and C_TradeSkillUI.GetAllRecipeIDs() or C_TradeSkillUI.GetFilteredRecipeIDs()
  local recipes = {}
  local count = 0
  for _, recipeID in ipairs(ids or {}) do
    local info = C_TradeSkillUI.GetRecipeInfo(recipeID)
    if info and info.learned then
      local schematic = C_TradeSkillUI.GetRecipeSchematic(recipeID, false)
      if schematic and schematic.outputItemID then
        local reagents = {}
        for _, slot in ipairs(schematic.reagentSlotSchematics) do
          local first = slot.reagents[1]
          if slot.required and slot.reagentType == BASIC and first and first.itemID then
            table.insert(reagents, { itemID = first.itemID, qty = slot.quantityRequired })
          end
        end
        recipes[recipeID] = {
          name = info.name,
          outputItemID = schematic.outputItemID,
          made = math.max(schematic.quantityMin or 1, 1),
          reagents = reagents,
        }
        count = count + 1
      end
    end
  end

  if count > 0 then
    WhatMatsDB.recipes[prof.professionName] = recipes
  end
  return prof.professionName, count
end

-- Producers from every scanned profession; primaryProf is indexed last so its
-- recipe wins when another profession makes the same item.
local function BuildProducerIndex(primaryProf)
  local byOutput, recipeIDs, profByOutput = {}, {}, {}
  local function add(profName, recipes)
    for recipeID, r in pairs(recipes) do
      byOutput[r.outputItemID] = r
      recipeIDs[r.outputItemID] = recipeID
      profByOutput[r.outputItemID] = profName
    end
  end
  for profName, recipes in pairs(WhatMatsDB.recipes) do
    if profName ~= primaryProf then add(profName, recipes) end
  end
  add(primaryProf, WhatMatsDB.recipes[primaryProf] or {})
  return byOutput, recipeIDs, profByOutput
end

-- Inventory (bags + bank) shared by every branch of a plan, loaded lazily.
local function NewPool()
  return setmetatable({}, { __index = function(t, itemID)
    local n = C_Item.GetItemCount(itemID, true, false, true, true)
    rawset(t, itemID, n)
    return n
  end })
end

local function CopyPool(pool)
  local copy = NewPool()
  for itemID, n in pairs(pool) do copy[itemID] = n end
  return copy
end

-- Sums each node's unmet amount (its own plus its subtree's) into node.short.
local function CollectGets(nodes, get)
  local total = 0
  for _, node in ipairs(nodes) do
    node.short = node.get + CollectGets(node.children, get)
    if node.get > 0 then get[node.itemID] = (get[node.itemID] or 0) + node.get end
    total = total + node.short
  end
  return total
end

local Plan

-- Surplus from multi-yield crafts goes back into the pool for later branches.
local function Craft(ctx, node, producer, crafts, rem, pool, visiting)
  local itemID = node.itemID
  visiting[itemID] = true
  for _, r in ipairs(producer.reagents) do
    table.insert(node.children, Plan(ctx, r.itemID, r.qty * crafts, pool, visiting, node.depth + 1))
  end
  visiting[itemID] = nil
  local made = crafts * producer.made
  pool[itemID] = pool[itemID] + math.max(made - rem, 0)
  node.made = made
  node.get = math.max(rem - made, 0)
  node.open = true
end

-- Most crafts whose whole reagent tree can come from inventory alone.
local function CoverableCrafts(ctx, itemID, producer, maxCrafts, pool, visiting, depth)
  local function covered(crafts)
    local probe = { itemID = itemID, depth = depth, children = {}, get = 0 }
    Craft(ctx, probe, producer, crafts, crafts * producer.made, CopyPool(pool), visiting)
    return CollectGets(probe.children, {}) == 0
  end
  local lo, hi = 0, maxCrafts
  while lo < hi do
    local mid = math.floor((lo + hi + 1) / 2)
    if covered(mid) then lo = mid else hi = mid - 1 end
  end
  return lo
end

-- expand[itemID]: true = always craft the shortfall, false = never craft,
-- nil = craft only what inventory fully covers.
Plan = function(ctx, itemID, qty, pool, visiting, depth)
  local node = { itemID = itemID, need = qty, depth = depth, children = {}, made = 0, get = 0 }
  node.used = math.min(pool[itemID], qty)
  pool[itemID] = pool[itemID] - node.used
  local rem = qty - node.used

  local producer = ctx.byOutput[itemID]
  if not producer or visiting[itemID] then
    node.get = rem
    return node
  end
  node.recipeID = ctx.recipeIDs[itemID]
  node.profName = ctx.profByOutput[itemID]

  local mode = WhatMatsDB.expand[itemID]
  local crafts = 0
  if mode == true then
    crafts = math.ceil(rem / producer.made)
  elseif mode == nil and rem > 0 then
    crafts = CoverableCrafts(ctx, itemID, producer, math.ceil(rem / producer.made), pool, visiting, depth)
  end
  if mode == true or crafts > 0 then
    Craft(ctx, node, producer, crafts, rem, pool, visiting)
  else
    node.get = rem
  end
  return node
end

function ns.FindRecipes(query)
  local wantItem = tonumber(query:match("|Hitem:(%d+)"))
  local wantRecipe = tonumber(query:match("|Henchant:(%d+)") or query:match("|Hspell:(%d+)"))
  local isLink = query:find("|H", 1, true) ~= nil
  local wantName = (query:match("%[(.-)%]") or query):lower()
  -- Recipe links may be titled "Engineering: Moonsight Rifle".
  local unprefixed = wantName:match("^.-:%s*(.+)$") or wantName

  local exact, partial = {}, {}
  for profName, recipes in pairs(WhatMatsDB.recipes) do
    for recipeID, r in pairs(recipes) do
      local hit = { profName = profName, recipeID = recipeID, recipe = r }
      local recipeName = r.name:lower()
      local itemName = (C_Item.GetItemNameByID(r.outputItemID) or ""):lower()
      if recipeID == wantRecipe or r.outputItemID == wantItem
        or recipeName == wantName or itemName == wantName
        or recipeName == unprefixed or itemName == unprefixed then
        table.insert(exact, hit)
      elseif not isLink and recipeName:find(wantName, 1, true) then
        table.insert(partial, hit)
      end
    end
  end
  return #exact > 0 and exact or partial
end

function ns.FindRecipeByID(recipeID)
  for profName, recipes in pairs(WhatMatsDB.recipes) do
    local r = recipes[recipeID]
    if r then return { profName = profName, recipeID = recipeID, recipe = r } end
  end
end

local function SortedList(counts)
  local list = {}
  for itemID, n in pairs(counts) do
    table.insert(list, { itemID = itemID, n = n, name = C_Item.GetItemNameByID(itemID) or "" })
  end
  table.sort(list, function(a, b) return a.name < b.name end)
  return list
end

local function MarkCrafted(nodes, crafted)
  for _, node in ipairs(nodes) do
    if node.open then crafted[node.itemID] = true end
    MarkCrafted(node.children, crafted)
  end
end

-- Inventory-free recipe math in a fixed shape: items in `crafted` are fully
-- crafted, everything else is a base material. Surplus from multi-yield
-- crafts is reused before crafting another batch.
local function Expand(byOutput, crafted, itemID, qty, totals, surplus, visiting)
  local producer = byOutput[itemID]
  if not crafted[itemID] or not producer or visiting[itemID] then
    totals[itemID] = (totals[itemID] or 0) + qty
    return
  end

  local fromSurplus = math.min(surplus[itemID] or 0, qty)
  surplus[itemID] = (surplus[itemID] or 0) - fromSurplus
  qty = qty - fromSurplus
  if qty <= 0 then return end

  local crafts = math.ceil(qty / producer.made)
  surplus[itemID] = surplus[itemID] + crafts * producer.made - qty

  visiting[itemID] = true
  for _, r in ipairs(producer.reagents) do
    Expand(byOutput, crafted, r.itemID, r.qty * crafts, totals, surplus, visiting)
  end
  visiting[itemID] = nil
end

function ns.Totals(hit, count, crafted)
  local byOutput = BuildProducerIndex(hit.profName)
  local totals, surplus = {}, {}
  local visiting = { [hit.recipe.outputItemID] = true }
  for _, r in ipairs(hit.recipe.reagents) do
    Expand(byOutput, crafted, r.itemID, r.qty * count, totals, surplus, visiting)
  end
  return totals
end

-- Parts reachable from the recipe that its own profession makes; other
-- professions' parts are left for the player to expand by hand.
function ns.CraftableParts(hit)
  local byOutput = {}
  for _, r in pairs(WhatMatsDB.recipes[hit.profName] or {}) do
    byOutput[r.outputItemID] = r
  end
  local parts = {}
  local seen = { [hit.recipe.outputItemID] = true }
  local function visit(reagents)
    for _, r in ipairs(reagents) do
      local producer = byOutput[r.itemID]
      if producer and not seen[r.itemID] then
        seen[r.itemID] = true
        table.insert(parts, r.itemID)
        visit(producer.reagents)
      end
    end
  end
  visit(hit.recipe.reagents)
  return parts
end

function ns.Compute(hit, count)
  local byOutput, recipeIDs, profByOutput = BuildProducerIndex(hit.profName)
  local ctx = { byOutput = byOutput, recipeIDs = recipeIDs, profByOutput = profByOutput }
  local pool = NewPool()
  local visiting = { [hit.recipe.outputItemID] = true }
  local tree = {}
  for _, r in ipairs(hit.recipe.reagents) do
    table.insert(tree, Plan(ctx, r.itemID, r.qty * count, pool, visiting, 0))
  end
  CollectGets(tree, {})

  local crafted = {}
  MarkCrafted(tree, crafted)
  local totals = SortedList(ns.Totals(hit, count, crafted))
  for _, l in ipairs(totals) do
    l.recipeID = recipeIDs[l.itemID]
  end

  -- Profit prices a shape that ignores inventory: only intermediates the
  -- player expanded count as crafted, so it can't shift as crafting drains bags.
  local expanded = {}
  for itemID, mode in pairs(WhatMatsDB.expand) do
    if mode == true then expanded[itemID] = true end
  end
  local priceTotals = SortedList(ns.Totals(hit, count, expanded))
  return { tree = tree, totals = totals, crafted = crafted, priceTotals = priceTotals }
end

-- No API says whether a vendor sells an item, so learn it from merchants visited.
-- Only gold purchases count; anything with a currency or item cost is skipped.
-- The listed price is per character (reputation discounts differ) and each visit overwrites it.
local function ScanMerchant()
  local changed = false
  for i = 1, GetMerchantNumItems() do
    local itemID = GetMerchantItemID(i)
    if itemID and GetMerchantItemCostInfo(i) == 0 then
      if not WhatMatsVendorDB[itemID] then
        WhatMatsVendorDB[itemID] = true
        changed = true
      end
      local copper = ns.MerchantUnitPrice(i)
      if copper then
        local listed = ns.prices.vendor[itemID]
        if not listed or listed.copper ~= copper then changed = true end
        ns.prices.vendor[itemID] = { copper = copper, time = time() }
      end
    end
  end
  if changed then ns.RefreshWindow() end
end

function ns.IsVendorItem(itemID)
  return WhatMatsVendorDB[itemID] == true
end

local function PrintTree(nodes, indent)
  for _, node in ipairs(nodes) do
    local line = string.format("%s%d x %s", indent, node.need, ns.ItemText(node.itemID))
    if node.made > 0 then line = line .. " - craft " .. node.made end
    Print(line)
    PrintTree(node.children, indent .. "  ")
  end
end

-- Say and Yell stay local so a stray /mats never broadcasts publicly.
local SHAREABLE = {
  PARTY = true, RAID = true, INSTANCE_CHAT = true, GUILD = true, OFFICER = true,
  WHISPER = true, CHANNEL = true, BN_WHISPER = true,
}

local MAX_CHAT = 255

local function ItemName(itemID)
  return C_Item.GetItemNameByID(itemID) or ("item " .. itemID)
end

-- BNet_GetBNetIDAccount is missing on some clients, so fall back to the
-- autocomplete lookup and then a scan of online friends.
local function FindBNetID(target)
  if not target then return end
  if BNet_GetBNetIDAccount then
    local id = BNet_GetBNetIDAccount(target)
    if id then return id end
  end
  if C_AutoComplete and C_AutoComplete.GetAutoCompletePresenceID then
    local id = C_AutoComplete.GetAutoCompletePresenceID(target)
    if id then return id end
  end
  if not (BNGetNumFriends and C_BattleNet and C_BattleNet.GetFriendAccountInfo) then return end
  local _, online = BNGetNumFriends()
  for i = 1, online or 0 do
    local info = C_BattleNet.GetFriendAccountInfo(i)
    local game = info and info.gameAccountInfo
    if info and (info.accountName == target or info.battleTag == target
      or (game and game.characterName == target)) then
      return info.bnetAccountID
    end
  end
end

-- Returns a function sending one line to the edit box's active chat, or nil.
local function ChatSender(editBox)
  local chatType = editBox and editBox.GetChatType and editBox:GetChatType()
  if not SHAREABLE[chatType] then return end
  if chatType == "BN_WHISPER" then
    local target = editBox:GetTellTarget()
    local id = FindBNetID(target)
    local sendBN = C_BattleNet and C_BattleNet.SendWhisper or BNSendWhisper
    if not id or not sendBN then
      Print("Couldn't find Battle.net friend '" .. tostring(target) .. "', printing here instead.")
      return
    end
    -- Battle.net rewrites links as "Item <id> <name>" for friends on another
    -- WoW version, so only send links when their game matches ours.
    local itemText = ItemName
    local info = C_BattleNet and C_BattleNet.GetAccountInfoByID and C_BattleNet.GetAccountInfoByID(id)
    local game = info and info.gameAccountInfo
    if WOW_PROJECT_ID and game and game.wowProjectID == WOW_PROJECT_ID then
      itemText = ns.ItemText
    end
    return function(line) sendBN(id, line) end, itemText
  end
  local target
  if chatType == "WHISPER" then
    target = editBox:GetTellTarget()
  elseif chatType == "CHANNEL" then
    target = editBox:GetChannelTarget()
  end
  local lang = editBox.languageID
  return function(line) C_ChatInfo.SendChatMessage(line, chatType, lang, target) end, ns.ItemText
end

-- Shared output ignores bags and expand toggles: everything the recipe's own
-- profession makes is broken down, anything another profession makes is not.
local function SendBreakdown(hit, count, send, itemText)
  local crafted = {}
  for _, r in pairs(WhatMatsDB.recipes[hit.profName] or {}) do
    crafted[r.outputItemID] = true
  end
  send(string.format("%dx %s (%s):", count, itemText(hit.recipe.outputItemID), hit.profName))
  local line = ""
  for _, l in ipairs(SortedList(ns.Totals(hit, count, crafted))) do
    local entry = string.format("%dx %s", l.n, itemText(l.itemID))
    if line == "" then
      line = entry
    elseif #line + 2 + #entry > MAX_CHAT then
      send(line)
      line = entry
    else
      line = line .. ", " .. entry
    end
  end
  if line ~= "" then send(line) end
end

local function PrintBreakdown(query, count, editBox)
  local matches = ns.FindRecipes(query)
  if #matches == 0 then
    Print("No known recipe matches '" .. query .. "'. Open the profession window once so it can be scanned.")
    return
  end
  if #matches > 1 then
    Print("Multiple matches, be more specific:")
    for i = 1, math.min(#matches, 10) do
      Print("  " .. matches[i].recipe.name)
    end
    return
  end

  local hit = matches[1]
  local send, itemText = ChatSender(editBox)
  if send then
    SendBreakdown(hit, count, send, itemText)
    return
  end
  local result = ns.Compute(hit, count)
  Print(string.format("%dx %s (%s):", count, hit.recipe.name, hit.profName))
  PrintTree(result.tree, "  ")
  Print("Totals:")
  for _, l in ipairs(result.totals) do
    local line = string.format("  %d x %s", l.n, ns.ItemText(l.itemID))
    local short = l.n - C_Item.GetItemCount(l.itemID, true, false, true, true)
    if short > 0 then line = line .. " (short " .. short .. ")" end
    Print(line)
  end
end

local function PrintHelp()
  Print("/mats  - toggle the window")
  Print("/mats <recipe name or shift-clicked link> [count]  - print breakdown (sent to party/raid/guild/whisper/channel when that chat mode is active)")
  Print("/mats scan  - rescan the open profession window")
  Print("/mats list  - show scanned professions")
  Print("/mats resetvendors  - forget all learned vendor items")
  Print("/mats help  - this help")
end

SLASH_WHATMATS1 = "/mats"
SlashCmdList.WHATMATS = function(msg, editBox)
  msg = strtrim(msg or "")
  if msg == "" then
    ns.ToggleWindow()
  elseif msg == "help" then
    PrintHelp()
  elseif msg == "scan" then
    local prof, n = ScanProfession()
    if prof then
      Print(string.format("Scanned %d %s recipes.", n, prof))
    else
      Print("Open your own profession window first.")
    end
  elseif msg == "resetvendors" then
    wipe(WhatMatsVendorDB)
    ns.RefreshWindow()
    Print("Vendor items cleared. Visit merchants to relearn them.")
  elseif msg == "list" then
    for profName, recipes in pairs(WhatMatsDB.recipes) do
      local n = 0
      for _ in pairs(recipes) do n = n + 1 end
      Print(string.format("%s: %d recipes", profName, n))
    end
  else
    local query, count = msg:match("^(.-)%s+(%d+)$")
    PrintBreakdown(query or msg, tonumber(count) or 1, editBox)
  end
end

local frame = CreateFrame("Frame")
frame:RegisterEvent("ADDON_LOADED")
frame:RegisterEvent("TRADE_SKILL_SHOW")
frame:RegisterEvent("TRADE_SKILL_LIST_UPDATE")
frame:RegisterEvent("MERCHANT_SHOW")
frame:RegisterEvent("MERCHANT_UPDATE")
frame:SetScript("OnEvent", function(_, event, arg1)
  if event == "ADDON_LOADED" then
    if arg1 == ADDON then
      if type(WhatMatsDB) ~= "table" then
        WhatMatsDB = { recipes = {} }
      end
      WhatMatsDB.expand = WhatMatsDB.expand or {}
      WhatMatsDB.tracked = WhatMatsDB.tracked or {}
      if type(WhatMatsVendorDB) ~= "table" then
        WhatMatsVendorDB = {}
      end
      if type(WhatMatsPriceDB) ~= "table" then
        WhatMatsPriceDB = { auctionCut = 0.05 }
      end
      -- ahCut was an on/off checkbox for the 5% cut.
      if WhatMatsPriceDB.auctionCut == nil then
        WhatMatsPriceDB.auctionCut = WhatMatsPriceDB.ahCut and 0.05 or 0
      end
      WhatMatsPriceDB.ahCut = nil
      -- Prices are per character (reputation, professions, AH). Older versions kept
      -- them account-wide in WhatMatsPriceDB, mixed across characters, so those are dropped.
      WhatMatsDB.prices = WhatMatsDB.prices or {}
      for _, k in ipairs({ "cost", "sale", "bought", "vendor", "self", "seen" }) do
        WhatMatsPriceDB[k] = nil
        WhatMatsDB.prices[k] = WhatMatsDB.prices[k] or {}
      end
      ns.prices = WhatMatsDB.prices
      ns.InitMinimapButton()
      ns.InitPricing()
    end
  elseif event == "MERCHANT_SHOW" or event == "MERCHANT_UPDATE" then
    ScanMerchant()
  else
    ScanProfession()
  end
end)
