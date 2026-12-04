-- CC_RobotNet chest_reviewer.
-- A stationary turtle placed ON TOP of a trapped chest. It registers the
-- chest with the hub and reports the chest contents whenever the chest has
-- been opened (redstone signal) and 30 seconds have passed.

local protocol = "CC_RobotNet"
local role = "chest_reviewer"
local SCAN_DELAY = 10      -- wait after the chest was opened
local SCAN_COOLDOWN = 10   -- do not scan more often than this
local SCAN_INTERVAL = 10   -- periodic report: keep the hub's view fresh

local function openModems()
    for _, side in ipairs(peripheral.getNames()) do
        if peripheral.getType(side) == "modem" then
            rednet.open(side)
        end
    end
end
openModems()
-- One host per chest: the turtle's label (the chest name) when set, else the
-- computer id. pcall keeps a duplicate name from crashing the turtle.
pcall(rednet.host, protocol, "CC_RobotNet-reviewer-" .. tostring(os.getComputerLabel() or os.getComputerID()))

local serverId = nil
local position = nil
local chestPosition = nil
local chestSide = nil
local lastScanAt = 0
local pendingScanAt = nil
local lastHello = 0
local lastGpsFix = 0

local function now()
    return os.epoch and (os.epoch("utc") / 1000) or os.clock()
end

local function gpsLocate(timeout)
    local ok, x, y, z = pcall(gps.locate, timeout or 3)
    if ok and type(x) == "number" and type(y) == "number" and type(z) == "number" then
        return { x = x, y = y, z = z }
    end
    return nil
end

-- Find the chest side: preferred setup is the turtle ON TOP of the chest.
local function findChest()
    for _, side in ipairs({ "bottom", "top", "front", "left", "right", "back" }) do
        local t = peripheral.getType(side)
        if t == "minecraft:trapped_chest"then
            return side
        end
    end
    return nil
end

local function hello()
    rednet.broadcast({
        type = "HELLO",
        role = role,
        name = os.getComputerLabel() or nil,
        position = position,
        chestPosition = chestPosition
    }, protocol)
end

local function scanChest()
    local chest = peripheral.wrap(chestSide)
    if not chest then return end

    local slots = {}
    local size = chest.size()
    for slot = 1, size do
        local detail = chest.getItemDetail(slot)
        if detail then
            slots[#slots + 1] = {
                slot = slot,
                name = detail.name,
                count = detail.count
            }
        end
    end

    local firstSlotName = nil
    local firstDetail = chest.getItemDetail(1)
    if firstDetail then firstSlotName = firstDetail.name end

    local report = {
        type = "CHEST_REPORT",
        role = role,
        name = os.getComputerLabel() or nil,
        position = position,
        chestPosition = chestPosition,
        firstSlotName = firstSlotName,
        slots = slots
    }

    if serverId then
        rednet.send(serverId, report, protocol)
    else
        rednet.broadcast(report, protocol)
    end
    print("Reported chest: " .. tostring(#slots) .. " filled slots")
end

term.clear()
term.setCursorPos(1, 1)
print("CC_RobotNet chest_reviewer")

chestSide = findChest()
if not chestSide then
    printError("No minecraft:trapped_chest found. Place the turtle on a trapped chest.")
end

position = gpsLocate(5)
if position then
    if chestSide == "bottom" then
        chestPosition = { x = position.x, y = position.y - 1, z = position.z }
    elseif chestSide == "top" then
        chestPosition = { x = position.x, y = position.y + 1, z = position.z }
    else
        -- Horizontal setup: report the turtle position as an estimate.
        chestPosition = { x = position.x, y = position.y, z = position.z }
    end
    print("GPS: " .. position.x .. "," .. position.y .. "," .. position.z)
else
    print("GPS: no fix yet")
end

while true do
    -- Redstone: the trapped chest powers us when a player opens it.
    -- Turtle redstone input may be a number (0-15) or a boolean (true/false).
    local signalOn = false
    if chestSide then
        local signal = redstone.getInput(chestSide) or 0
        if type(signal) == "number" then
            signalOn = signal > 0
        elseif signal == true then
            signalOn = true
        end
    end

    -- Wait SCAN_DELAY seconds after the chest was opened, answering pings the
    -- whole time (a blocking sleep would get us pruned by the hub).
    if signalOn and chestSide and not pendingScanAt and now() - lastScanAt > SCAN_COOLDOWN then
        pendingScanAt = now() + SCAN_DELAY
        print("Chest opened, scanning in " .. tostring(SCAN_DELAY) .. "s...")
    end

    if pendingScanAt and now() >= pendingScanAt then
        pendingScanAt = nil
        scanChest()
        lastScanAt = now()
    end

    -- Periodic report: every SCAN_INTERVAL seconds, even when nobody opens
    -- the chest, so the hub always knows the current contents.
    if chestSide and now() - lastScanAt > SCAN_INTERVAL then
        scanChest()
        lastScanAt = now()
    end

    local sender, message = rednet.receive(protocol, 1)
    if sender and type(message) == "table" then
        if message.type == "WELCOME" then
            serverId = sender
            print("Connected to hub #" .. tostring(serverId))
        elseif message.type == "PING" then
            rednet.send(sender, { type = "PONG", nonce = message.nonce }, protocol)
        end
    end

    -- Keep the registration fresh and the GPS position up to date. The
    -- timestamp updates even on failure, so gps.locate does not run every
    -- loop and swallow incoming messages.
    if now() - lastGpsFix > 60 then
        lastGpsFix = now()
        local fix = gpsLocate(3)
        if fix then
            position = fix
            if chestSide == "bottom" then
                chestPosition = { x = position.x, y = position.y - 1, z = position.z }
            elseif chestSide == "top" then
                chestPosition = { x = position.x, y = position.y + 1, z = position.z }
            end
        end
    end

    if now() - lastHello > 60 then
        lastHello = now()
        hello()
    end
end
