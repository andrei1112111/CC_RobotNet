local Utils = dofile("/CC_RobotNet/hub/lib/utils.lua")

local Chests = {}
Chests.__index = Chests

local COAL = "minecraft:coal"

local function manhattan(a, b)
    return math.abs(a.x - b.x) + math.abs(a.y - b.y) + math.abs(a.z - b.z)
end

function Chests.positionKey(position)
    if type(position) ~= "table" then return nil end
    return string.format("%d,%d,%d",
        math.floor(tonumber(position.x) or 0),
        math.floor(tonumber(position.y) or 0),
        math.floor(tonumber(position.z) or 0))
end

function Chests.new(config, state)
    return setmetatable({ config = config, state = state }, Chests)
end

function Chests:getAll()
    return Utils.sortedValues(self.state.chests or {}, function(a, b)
        return tostring(a.id) < tostring(b.id)
    end)
end

function Chests:getById(chestId)
    if type(chestId) ~= "string" then return nil end
    for _, chest in pairs(self.state.chests or {}) do
        if chest.id == chestId then return chest end
    end
    return nil
end

function Chests:getByKey(key)
    return (self.state.chests or {})[key]
end

function Chests:effectiveKind(chest)
    return chest.kindManual or chest.kind or "resources"
end

function Chests:coal(chest)
    return tonumber((chest.items or {})[COAL]) or 0
end

function Chests:register(computerId, position, chestPosition, name)
    local key = Chests.positionKey(chestPosition) or Chests.positionKey(position)
    if not key then return nil end

    local chest = self.state.chests[key]
    if not chest then
        local number = self.state.nextChestNumber
        self.state.nextChestNumber = number + 1
        chest = {
            id = string.format("chest-%06d", number),
            name = type(name) == "string" and name ~= "" and name or nil,
            position = chestPosition or position,
            kind = "resources",
            kindManual = nil,
            items = {},
            reviewerId = computerId,
            registeredAt = Utils.now(),
            lastReportAt = nil
        }
        self.state.chests[key] = chest
    end
    chest.reviewerId = computerId
    if type(name) == "string" and name ~= "" then
        chest.name = name
    end
    return chest
end

function Chests:updateReport(computerId, report)
    local chest = self:register(computerId, report.position, report.chestPosition, report.name)
    if not chest then return nil end

    local items = {}
    local firstSlotName = report.firstSlotName
    if type(report.slots) == "table" then
        for _, slot in ipairs(report.slots) do
            if type(slot.name) == "string" and slot.name ~= "" then
                items[slot.name] = (items[slot.name] or 0) + (tonumber(slot.count) or 0)
            end
        end
    end
    chest.items = items
    chest.firstSlotName = firstSlotName
    chest.lastReportAt = Utils.now()

    -- Auto-classify only while the kind was not chosen manually on the monitor.
    if not chest.kindManual then
        chest.kind = (firstSlotName == COAL) and "fuel" or "resources"
    end

    local total = 0
    for _, count in pairs(items) do total = total + count end
    print("[chests] " .. chest.id .. " report: " .. #(report.slots or {}) .. " slots, first=" .. tostring(firstSlotName))

    return chest
end

function Chests:setKind(chestId, kind)
    local chest = self:getById(chestId)
    if not chest then return false, "Unknown chest" end
    if kind ~= "fuel" and kind ~= "resources" then return false, "Bad kind" end
    chest.kindManual = kind
    return true
end

function Chests:getFuelChests()
    local list = {}
    for _, chest in pairs(self.state.chests or {}) do
        if self:effectiveKind(chest) == "fuel" then
            list[#list + 1] = chest
        end
    end
    return list
end

function Chests:getResourceChests()
    local list = {}
    for _, chest in pairs(self.state.chests or {}) do
        if self:effectiveKind(chest) == "resources" then
            list[#list + 1] = chest
        end
    end
    return list
end

function Chests:totalFuel()
    local total = 0
    for _, chest in pairs(self.state.chests or {}) do
        if self:effectiveKind(chest) == "fuel" then
            total = total + self:coal(chest)
        end
    end
    return total
end

function Chests:nearestFuelChest(position, minCoal)
    if type(position) ~= "table" then return nil, nil end
    local best, bestDistance = nil, math.huge
    for _, chest in pairs(self.state.chests or {}) do
        if self:effectiveKind(chest) == "fuel" and self:coal(chest) >= (minCoal or 0) then
            local distance = manhattan(chest.position, position)
            if distance < bestDistance then
                best, bestDistance = chest, distance
            end
        end
    end
    return best, bestDistance
end

function Chests:takeFuel(position, amount)
    local chest = self:getByKey(Chests.positionKey(position))
    if not chest then return end
    chest.items[COAL] = math.max(0, self:coal(chest) - (amount or 0))
end

function Chests:addItems(position, item, count)
    local chest = self:getByKey(Chests.positionKey(position))
    if not chest then return end
    chest.items[item] = (chest.items[item] or 0) + (count or 0)
end

function Chests:takeItems(position, item, count)
    local chest = self:getByKey(Chests.positionKey(position))
    if not chest then return end
    chest.items[item] = math.max(0, (chest.items[item] or 0) - (count or 0))
end

function Chests:itemCount(item)
    local total = 0
    for _, chest in pairs(self.state.chests or {}) do
        if self:effectiveKind(chest) == "resources" then
            total = total + (tonumber(chest.items[item]) or 0)
        end
    end
    return total
end

function Chests:resourceList()
    local counts = {}
    for _, chest in pairs(self.state.chests or {}) do
        if self:effectiveKind(chest) == "resources" then
            for name, count in pairs(chest.items or {}) do
                counts[name] = (counts[name] or 0) + count
            end
        end
    end
    local list = {}
    for name, count in pairs(counts) do
        list[#list + 1] = { name = name, count = count }
    end
    table.sort(list, function(a, b) return a.name < b.name end)
    return list
end

-- Plan to balance coal between fuel chests: list of {from, to, amount} moves.
-- `projected` (optional): map chestId -> coal count that already includes
-- in-flight moves, so the plan does not create ping-pong work.
function Chests:distributionPlan(projected)
    local chests = self:getFuelChests()
    if #chests < 2 then return {} end

    local entries = {}
    local total = 0
    for _, chest in ipairs(chests) do
        local coal = projected and (projected[chest.id] or 0) or self:coal(chest)
        entries[#entries + 1] = { id = chest.id, coal = coal }
        total = total + coal
    end
    if total == 0 then return {} end

    local average = total / #entries
    local moves = {}

    while true do
        local rich, poor = nil, nil
        for _, entry in ipairs(entries) do
            if not rich or entry.coal > rich.coal then rich = entry end
            if not poor or entry.coal < poor.coal then poor = entry end
        end
        if not rich or not poor or rich == poor then break end
        if (rich.coal - average) < 8 or (average - poor.coal) < 8 then break end

        local amount = math.floor(math.min(rich.coal - average, average - poor.coal))
        if amount < 16 then break end

        moves[#moves + 1] = { from = rich.id, to = poor.id, amount = amount }
        rich.coal = rich.coal - amount
        poor.coal = poor.coal + amount
    end

    return moves
end

-- Fuel chests with coal, richest first; used as sources for refill tasks.
function Chests:fuelSources(excludeId)
    local list = {}
    for _, chest in pairs(self.state.chests or {}) do
        if chest.id ~= excludeId and self:effectiveKind(chest) == "fuel" and self:coal(chest) > 0 then
            list[#list + 1] = { id = chest.id, position = chest.position, amount = self:coal(chest) }
        end
    end
    table.sort(list, function(a, b) return a.amount > b.amount end)
    return list
end

-- Resource chests holding the item, richest first.
function Chests:itemSources(item)
    local list = {}
    for _, chest in pairs(self.state.chests or {}) do
        if self:effectiveKind(chest) == "resources" then
            local count = tonumber(chest.items[item]) or 0
            if count > 0 then
                list[#list + 1] = { position = chest.position, amount = count }
            end
        end
    end
    table.sort(list, function(a, b) return a.amount > b.amount end)
    return list
end

-- Remove chests whose reviewer turtle has not answered for more than
-- 2 * pingIntervalSeconds. A live reviewer answers every ping (10s) and
-- re-registers the chest on its next HELLO when it comes back.
function Chests:pruneStale(now)
    local threshold = self.config.pingIntervalSeconds * 2
    for key, chest in pairs(self.state.chests or {}) do
        local reviewerId = chest.reviewerId
        local reviewer = reviewerId and (self.state.turtles or {})[tostring(reviewerId)] or nil

        local reference
        if reviewer then
            reference = reviewer.lastPongAt or reviewer.lastMessageAt or reviewer.registeredAt
        else
            reference = chest.lastReportAt or chest.registeredAt
        end

        if reference == nil or now - reference > threshold then
            self.state.chests[key] = nil
            if reviewer and reviewer.role == "chest_reviewer" then
                self.state.turtles[tostring(reviewerId)] = nil
            end
        end
    end
end

return Chests
