-- CC_RobotNet supply_worker.
-- Everything goTo_worker does, plus moving items between chests for supply
-- jobs assigned by the hub (refill, distribution, resource delivery).

local protocol = "CC_RobotNet"
local role = "supply_worker"
local OWNER = "andrei1112111"
local REPO = "CC_RobotNet"
local BRANCH = "main"
local BASE = "https://raw.githubusercontent.com/" .. OWNER .. "/" .. REPO .. "/" .. BRANCH
local FUEL_LOW_MULTIPLIER = 3   -- refuel when fuel < 3 * distance to the nearest chest
local REFUEL_SUCCESS_FACTOR = 2 -- success: fuel gained >= 2 * fuel spent on the trip
local MAX_LIFT = 6              -- max climb above the target to bypass obstacles
local COAL = "minecraft:coal"

-- ---------------------------------------------------------------------------
-- Modem
-- ---------------------------------------------------------------------------

local function openModems()
    for _, side in ipairs(peripheral.getNames()) do
        if peripheral.getType(side) == "modem" then
            rednet.open(side)
        end
    end
end
openModems()
-- One host per turtle: the label when set, else the computer id.
pcall(rednet.host, protocol, "CC_RobotNet-worker-" .. tostring(os.getComputerLabel() or os.getComputerID()))

-- ---------------------------------------------------------------------------
-- State
-- ---------------------------------------------------------------------------

local serverId = nil
local position = nil
local facing = { x = 1, z = 0 }
local taskState = "idle"          -- idle | assigned | going | refueling | waiting
local statusText = "Idle"
local progress = nil
local canReturnHome = true
local stuckCounter = 0

-- Supply job: {taskId, kind, item, moves = {{from,to,amount}}, moveIndex,
--              carry, taken, deposited, lastFrom, lastTo}
local job = nil
local jobPhase = "idle"           -- idle | collect | deliver

-- Chest access gate: the turtle waits for the server's CHEST_GRANT before
-- touching a chest, parking a few blocks away so it does not block others.
local gate = nil                  -- {chestPosition, granted, requestedAt, parked}
local releaseChest                -- forward declaration: used by handleMessage

local refuel = nil
local nearestChest = nil
local waitTarget = nil
local waitChestId = nil
local waitChestPosition = nil
local waitReported = false

-- Loop detection: a cycle of length n < 10 repeated twice in the recent
-- movement history means the turtle is stuck in a loop. The history resets
-- when a new job, a job move, or a refuel trip starts.
local MAX_CYCLE = 10
local HISTORY_SIZE = 40
local positionHistory = {}
local historyCount = 0
local justClimbed = false

local function cellKey(p)
    return string.format("%d,%d,%d", p.x, p.y, p.z)
end

local function resetNavigation()
    positionHistory = {}
    historyCount = 0
    justClimbed = false
end

local function recordPosition()
    if not position then return end
    historyCount = historyCount + 1
    positionHistory[((historyCount - 1) % HISTORY_SIZE) + 1] = cellKey(position)
end

local function detectLoop()
    if historyCount < 4 then return false end
    local function at(i)
        return positionHistory[((historyCount - i) % HISTORY_SIZE) + 1]
    end
    for n = 2, MAX_CYCLE - 1 do
        if historyCount >= 2 * n then
            local match = true
            for i = 1, n do
                if at(i) ~= at(i + n) then
                    match = false
                    break
                end
            end
            if match then return true end
        end
    end
    return false
end

local lastTelemetry = 0
local lastChestAsk = 0
local lastHello = 0
local lastRefuelRequest = 0
local lastGpsFix = 0
local refuelDeniedAt = 0

local function now()
    return os.epoch and (os.epoch("utc") / 1000) or os.clock()
end

-- ---------------------------------------------------------------------------
-- GPS
-- ---------------------------------------------------------------------------

local function gpsLocate(timeout)
    local ok, x, y, z = pcall(gps.locate, timeout or 3)
    if ok and type(x) == "number" and type(y) == "number" and type(z) == "number" then
        return { x = x, y = y, z = z }
    end
    return nil
end

-- Determine the real facing with GPS: step forward, compare positions and
-- step back. The worker cannot assume its facing on boot. Retried later if
-- the first attempt fails.
local facingKnown = false

local function calibrateFacing()
    if not position then return false end
    local start = position
    for _ = 1, 4 do
        if turtle.forward() then
            local fix = gpsLocate(5)
            if fix and (fix.x ~= start.x or fix.z ~= start.z) then
                if fix.x > start.x then
                    facing.x, facing.z = 1, 0
                elseif fix.x < start.x then
                    facing.x, facing.z = -1, 0
                elseif fix.z > start.z then
                    facing.x, facing.z = 0, 1
                else
                    facing.x, facing.z = 0, -1
                end
                facingKnown = true
                turtle.back()
                position = start
                return true
            end
            turtle.back()
            return false
        end
        turtle.turnRight()
    end
    return false
end

-- ---------------------------------------------------------------------------
-- Movement
-- ---------------------------------------------------------------------------

local function turnLeft()
    turtle.turnLeft()
    local nx, nz = facing.z, -facing.x
    facing.x, facing.z = nx, nz
end

local function turnRight()
    turtle.turnRight()
    local nx, nz = -facing.z, facing.x
    facing.x, facing.z = nx, nz
end

local function face(dx, dz)
    if facing.x == dx and facing.z == dz then return true end
    for _ = 1, 4 do
        turnRight()
        if facing.x == dx and facing.z == dz then return true end
    end
    return false
end

local function moveForward()
    if turtle.forward() then
        position.x = position.x + facing.x
        position.z = position.z + facing.z
        return true
    end
    return false
end

local function moveUp()
    if turtle.up() then
        position.y = position.y + 1
        return true
    end
    return false
end

local function moveDown()
    if turtle.down() then
        position.y = position.y - 1
        return true
    end
    return false
end

local function approachCell(target)
    if type(target) ~= "table" or not position then return nil end
    local candidates = {
        { x = target.x + 1, y = target.y, z = target.z },
        { x = target.x - 1, y = target.y, z = target.z },
        { x = target.x, y = target.y, z = target.z + 1 },
        { x = target.x, y = target.y, z = target.z - 1 },
        { x = target.x, y = target.y + 1, z = target.z }
    }
    table.sort(candidates, function(a, b)
        local pa = (a.y == target.y) and 0 or 1
        local pb = (b.y == target.y) and 0 or 1
        if pa ~= pb then return pa < pb end
        local da = math.abs(a.x - position.x) + math.abs(a.y - position.y) + math.abs(a.z - position.z)
        local db = math.abs(b.x - position.x) + math.abs(b.y - position.y) + math.abs(b.z - position.z)
        return da < db
    end)
    return candidates[1]
end

-- One step toward the target: hug the ground, climb only to bypass obstacles,
-- never break blocks.
local function tryHorizontal(target)
    local dx = target.x - position.x
    local dz = target.z - position.z
    local axes
    if math.abs(dx) >= math.abs(dz) then
        axes = { { dx, 0 }, { 0, dz } }
    else
        axes = { { 0, dz }, { dx, 0 } }
    end
    for _, axis in ipairs(axes) do
        if axis[1] ~= 0 or axis[2] ~= 0 then
            local sx = axis[1] > 0 and 1 or (axis[1] < 0 and -1 or 0)
            local sz = axis[2] > 0 and 1 or (axis[2] < 0 and -1 or 0)
            if face(sx, sz) and not turtle.detect() then
                if moveForward() then return true end
            end
        end
    end
    return false
end

local function stepToward(target)
    local dx = target.x - position.x
    local dz = target.z - position.z
    local dy = target.y - position.y

    -- 0) Vertically aligned with the target column: move straight up/down
    --    only, never use the obstacle bypass climb here.
    if dx == 0 and dz == 0 then
        if dy < 0 then
            if not turtle.detectDown() and moveDown() then return true end
        elseif dy > 0 then
            if not turtle.detectUp() and moveUp() then return true end
        end
        return false
    end

    -- 1) Ground hugging: descend toward the target height when we are above
    --    it and not in the middle of a climb bypass.
    if not justClimbed and position.y > target.y then
        if not turtle.detectDown() and moveDown() then return true end
    end

    -- 2) Horizontal progress toward the target.
    if tryHorizontal(target) then
        justClimbed = false
        return true
    end

    -- 3) Blocked: climb over the obstacle (limited lift). Keep climbing until
    --    horizontal movement is possible again, so the turtle does not jump
    --    up and immediately fall back down.
    if not turtle.detectUp() and position.y < target.y + MAX_LIFT then
        if moveUp() then
            justClimbed = true
            return true
        end
    end
    justClimbed = false

    -- 4) Sideways detour at the same level.
    local perp = { { facing.z, -facing.x }, { -facing.z, facing.x } }
    for _, dir in ipairs(perp) do
        if face(dir[1], dir[2]) and not turtle.detect() then
            if moveForward() then return true end
        end
    end

    -- 5) Descend while above the target.
    if position.y > target.y and not turtle.detectDown() then
        if moveDown() then return true end
    end

    return false
end

local function headingText()
    if facing.z ~= 0 then
        if facing.z > 0 then return "south" end
        return "north"
    end
    if facing.x > 0 then return "east" end
    return "west"
end

-- True when the turtle stands directly next to the target block (same level
-- or exactly above/below), never diagonally.
local function adjacentTo(target)
    local dx = math.abs(target.x - position.x)
    local dy = target.y - position.y
    local dz = math.abs(target.z - position.z)
    if dy == 0 then
        return (dx == 1 and dz == 0) or (dx == 0 and dz == 1)
    end
    return dx == 0 and dz == 0 and math.abs(dy) == 1
end

local function faceChest(target)
    local dx = target.x - position.x
    local dz = target.z - position.z
    local dy = target.y - position.y
    if dx ~= 0 or dz ~= 0 then
        local sx = dx > 0 and 1 or (dx < 0 and -1 or 0)
        local sz = dz > 0 and 1 or (dz < 0 and -1 or 0)
        face(sx, sz)
        return "front"
    end
    if dy < 0 then return "bottom" end
    if dy > 0 then return "top" end
    return nil
end

-- ---------------------------------------------------------------------------
-- Inventory helpers
-- ---------------------------------------------------------------------------

local function suckFrom(side, count)
    if side == "bottom" then return turtle.suckDown(count) end
    if side == "top" then return turtle.suckUp(count) end
    return turtle.suck(count)
end

local function dropTo(side, count)
    if side == "bottom" then return turtle.dropDown(count) end
    if side == "top" then return turtle.dropUp(count) end
    if count then return turtle.drop(count) end
    return turtle.drop()
end

local function takeItem(item, maxCount, side)
    local chest = peripheral.wrap(side)
    if not chest or not chest.list then return 0 end
    local remaining = maxCount
    for _ = 1, 64 do
        if remaining <= 0 then break end
        local free = nil
        for slot = 1, 16 do
            if turtle.getItemCount(slot) == 0 then
                free = slot
                break
            end
        end
        if not free then break end
        turtle.select(free)
        suckFrom(side, math.min(remaining, 64))
        local detail = turtle.getItemDetail()
        if not detail then break end
        if detail.name == item then
            remaining = remaining - math.min(detail.count, remaining)
        else
            dropTo(side)
        end
    end
    return maxCount - remaining
end

-- Count an item in a wrapped inventory, or nil when it cannot be read.
local function chestItemCount(chest, item)
    local ok, slots = pcall(chest.list)
    if not ok then return nil end
    local total = 0
    for _, entry in pairs(slots) do
        if entry.name == item then total = total + entry.count end
    end
    return total
end

-- Deposit up to count of the item into the container on `side`. After each
-- drop the turtle waits for the chest to confirm the items actually landed;
-- without confirmation (full chest, missing container) it stops. Nothing is
-- dropped unless a container is there.
local function depositItem(item, count, side)
    local chest = peripheral.wrap(side)
    if not chest or not chest.list then
        return 0
    end

    local remaining = count
    for slot = 1, 16 do
        if remaining <= 0 then break end
        turtle.select(slot)
        local detail = turtle.getItemDetail()
        if detail and detail.name == item then
            local n = math.min(detail.count, remaining)
            local before = chestItemCount(chest, item) or 0
            dropTo(side, n)

            -- Confirmation: the chest count must go up, otherwise the drop
            -- did not land (chest full, container gone) and we stop pushing.
            local landed = 0
            local deadline = os.clock() + 3
            while os.clock() < deadline do
                local after = chestItemCount(chest, item)
                if after == nil then break end
                if after > before then
                    landed = after - before
                    break
                end
                sleep(0.25)
            end
            if landed <= 0 then
                break
            end
            remaining = remaining - math.min(landed, remaining)
        end
    end
    return count - remaining
end

local function refuelAll()
    for slot = 1, 16 do
        turtle.select(slot)
        local detail = turtle.getItemDetail()
        if detail and detail.name == COAL then
            turtle.refuel()
        end
    end
end

-- ---------------------------------------------------------------------------
-- Messaging
-- ---------------------------------------------------------------------------

local function sendToServer(message)
    if serverId then
        rednet.send(serverId, message, protocol)
    else
        rednet.broadcast(message, protocol)
    end
end

local function sendTelemetry()
    lastTelemetry = now()
    sendToServer({
        type = "TELEMETRY",
        role = role,
        taskId = job and job.taskId or nil,
        taskState = taskState,
        progress = progress,
        statusText = statusText,
        position = position,
        positionSource = "gps",
        heading = headingText(),
        fuel = turtle.getFuelLevel(),
        fuelLimit = turtle.getFuelLimit(),
        canReturnHome = canReturnHome
    })
end

local function handleMessage(sender, message)
    if type(message) ~= "table" then return end

    if message.type == "WELCOME" then
        serverId = sender
    elseif message.type == "PING" then
        rednet.send(sender, { type = "PONG", nonce = message.nonce }, protocol)
    elseif message.type == "ASSIGN_TASK" and message.kind == "supply" then
        local data = message.data or {}
        if type(data.moves) == "table" and #data.moves > 0 then
            job = {
                taskId = message.taskId,
                kind = data.kind or "supply",
                item = data.item or COAL,
                moves = data.moves,
                moveIndex = 1,
                carry = 0,
                taken = 0,
                deposited = 0,
                lastFrom = nil,
                lastTo = nil
            }
            jobPhase = "collect"
            taskState = "assigned"
            statusText = "Supply job: " .. tostring(job.item)
            progress = 0
            resetNavigation()
            print("[job] supply " .. job.item .. " (" .. #data.moves .. " moves)")
        end
    elseif message.type == "CHEST_GRANT" then
        if gate and type(message.chestPosition) == "table" then
            local g, p = gate.chestPosition, message.chestPosition
            if g.x == p.x and g.y == p.y and g.z == p.z then
                gate.granted = true
                resetNavigation()
                print("[chest] access granted")
            end
        end
    elseif message.type == "CHEST_WAIT" then
        statusText = "Waiting for chest access"
    elseif message.type == "CANCEL_TASK" then
        releaseChest()
        job = nil
        jobPhase = "idle"
        taskState = "idle"
        statusText = "Cancelled"
        progress = nil
        print("[job] Cancelled")
    elseif message.type == "REFORMAT" and type(message.role) == "string" and message.role ~= role then
        print("[reformat] to " .. message.role)
        releaseChest()
        job = nil
        jobPhase = "idle"
        taskState = "idle"
        shell.run("wget run " .. BASE .. "/turtle/install.lua " .. message.role)
        sleep(30)
        rednet.broadcast({ type = "HELLO", role = role, name = os.getComputerLabel() or nil }, protocol)
    elseif message.type == "FUEL_ALLOW" then
        if message.ok and type(message.position) == "table" then
            refuel = {
                chestPosition = message.position,
                chestId = message.chestId,
                limit = tonumber(message.limit) or 100,
                startFuel = turtle.getFuelLevel(),
                arrivalFuel = nil,
                arrived = false,
                stuck = 0
            }
            taskState = "refueling"
            statusText = "Going to refuel"
            resetNavigation()
        else
            refuelDeniedAt = now()
            taskState = job and "assigned" or "idle"
            statusText = "Refuel denied, keeping calm"
        end
    elseif message.type == "NEAREST_CHEST" and type(message.position) == "table" then
        nearestChest = {
            position = message.position,
            distance = tonumber(message.distance)
        }
    elseif message.type == "RETRY_REFUEL" and type(message.position) == "table" then
        refuel = {
            chestPosition = message.position,
            chestId = message.chestId,
            limit = tonumber(message.limit) or 100,
            startFuel = turtle.getFuelLevel(),
            arrivalFuel = nil,
            arrived = false,
            stuck = 0
        }
        taskState = "refueling"
        statusText = "Retrying refuel"
        waitTarget = nil
        resetNavigation()
    end
end

-- ---------------------------------------------------------------------------
-- Fuel service (same as goTo_worker)
-- ---------------------------------------------------------------------------

local function fuelNumber()
    local fuel = turtle.getFuelLevel()
    if fuel == "unlimited" then return nil end
    return fuel
end

local function shouldRefuel()
    local fuel = fuelNumber()
    if fuel == nil then return false end
    if fuel < 5 then return true end
    if now() - refuelDeniedAt < 60 then return false end
    if nearestChest and nearestChest.distance and nearestChest.distance > 0 then
        if fuel < FUEL_LOW_MULTIPLIER * nearestChest.distance then return true end
    end
    return false
end

local function refuelStep()
    local fuel = fuelNumber()
    if fuel == nil then
        taskState = "idle"
        refuel = nil
        return
    end

    if not refuel then
        if now() - lastRefuelRequest > 10 then
            lastRefuelRequest = now()
            sendToServer({ type = "FUEL_REQUEST", reason = "low" })
        end
        return
    end

    if not refuel.arrived then
        local target = approachCell(refuel.chestPosition)
        if not position or not target then
            refuel = nil
            taskState = "idle"
            statusText = "No GPS fix"
            return
        end

        local moved = stepToward(target)
        if not moved then
            refuel.stuck = (refuel.stuck or 0) + 1
        else
            refuel.stuck = 0
        end

        if refuel.stuck > 60 or detectLoop() then
            sendToServer({
                type = "REFUEL_RESULT",
                success = false,
                chestPosition = refuel.chestPosition,
                chestId = refuel.chestId,
                taken = 0
            })
            refuel = nil
            taskState = "waiting"
            statusText = "Cannot reach the chest"
        end

        if adjacentTo(refuel.chestPosition) then
            refuel.arrived = true
            refuel.arrivalFuel = fuel
        end
        return
    end

    local side = faceChest(refuel.chestPosition)
    local taken = side and takeItem(COAL, refuel.limit, side) or 0
    refuelAll()
    local gained = turtle.getFuelLevel() - refuel.arrivalFuel
    local spent = math.max(0, refuel.startFuel - refuel.arrivalFuel)
    local success = gained >= REFUEL_SUCCESS_FACTOR * spent

    local chestPosition = refuel.chestPosition
    local chestId = refuel.chestId
    refuel = nil

    if success then
        taskState = job and "assigned" or "idle"
        statusText = job and "Back to work" or "Idle"
        sendToServer({
            type = "REFUEL_RESULT",
            success = true,
            chestPosition = chestPosition,
            chestId = chestId,
            taken = taken
        })
    else
        waitTarget = { x = chestPosition.x + 1, y = chestPosition.y, z = chestPosition.z }
        waitChestId = chestId
        waitChestPosition = chestPosition
        waitReported = false
        taskState = "waiting"
        statusText = "Waiting at the chest"
        sendToServer({
            type = "REFUEL_RESULT",
            success = false,
            chestPosition = chestPosition,
            chestId = chestId,
            taken = taken
        })
    end
end

-- ---------------------------------------------------------------------------
-- Supply job state machine
-- ---------------------------------------------------------------------------

-- A cell a few blocks away from the chest, where a waiting turtle parks so
-- it does not block the chest.
local function parkCell(target)
    if not position then return nil end
    local candidates = {
        { x = target.x + 3, y = target.y, z = target.z },
        { x = target.x - 3, y = target.y, z = target.z },
        { x = target.x, y = target.y, z = target.z + 3 },
        { x = target.x, y = target.y, z = target.z - 3 }
    }
    table.sort(candidates, function(a, b)
        local da = math.abs(a.x - position.x) + math.abs(a.y - position.y) + math.abs(a.z - position.z)
        local db = math.abs(b.x - position.x) + math.abs(b.y - position.y) + math.abs(b.z - position.z)
        return da < db
    end)
    return candidates[1]
end

-- Give the chest lock back to the server, if we hold one.
releaseChest = function()
    if gate then
        sendToServer({ type = "CHEST_ACCESS", action = "release", chestPosition = gate.chestPosition })
        gate = nil
    end
end

-- Abort the whole job and tell the hub it failed.
local function abortJob(reason)
    releaseChest()
    sendToServer({
        type = "SUPPLY_RESULT",
        taskId = job.taskId,
        item = job.item,
        taken = job.taken,
        deposited = job.deposited,
        fromPosition = job.lastFrom,
        toPosition = job.lastTo,
        failed = true,
        reason = reason
    })
    statusText = "Supply failed: " .. reason
    taskState = "idle"
    job = nil
    jobPhase = "idle"
    print("[job] Failed: " .. reason)
end

-- Request the chest lock and park away until granted. Returns true while
-- the turtle is still waiting.
local function waitForChest(chestPosition)
    if not gate then
        gate = { chestPosition = chestPosition, granted = false, requestedAt = 0, parked = false }
    end
    if os.clock() - gate.requestedAt > 5 then
        gate.requestedAt = os.clock()
        sendToServer({ type = "CHEST_ACCESS", action = "request", chestPosition = chestPosition })
    end
    local park = parkCell(chestPosition)
    if park and not gate.parked then
        if not stepToward(park) then
            stuckCounter = stuckCounter + 1
        else
            stuckCounter = 0
        end
        if position.x == park.x and position.y == park.y and position.z == park.z then
            gate.parked = true
            resetNavigation()
        end
        if stuckCounter > 60 or detectLoop() then
            abortJob(stuckCounter > 60 and "Stuck" or "Looped")
        end
    end
    return true
end

-- After being granted: leave the park spot and walk back to the chest.
-- Returns true while the turtle is still on its way.
local function returnToChest(chestPosition)
    local approach = approachCell(chestPosition)
    if approach and not (position.x == approach.x and position.y == approach.y and position.z == approach.z) then
        if not stepToward(approach) then
            stuckCounter = stuckCounter + 1
        else
            stuckCounter = 0
        end
        if stuckCounter > 60 or detectLoop() then
            abortJob(stuckCounter > 60 and "Stuck" or "Looped")
        end
        return true
    end
    gate.parked = false
    resetNavigation()
    return false
end

local function jobStep()
    if not job then
        jobPhase = "idle"
        return
    end
    if not position then
        statusText = "No GPS fix"
        return
    end

    local move = job.moves[job.moveIndex]

    if jobPhase == "collect" then
        if not move then
            -- Everything is done: report the result.
            releaseChest()
            sendToServer({
                type = "SUPPLY_RESULT",
                taskId = job.taskId,
                item = job.item,
                taken = job.taken,
                deposited = job.deposited,
                fromPosition = job.lastFrom,
                toPosition = job.lastTo
            })
            statusText = "Supply done"
            taskState = "idle"
            job = nil
            jobPhase = "idle"
            progress = 100
            print("[job] Done")
            return
        end

        local target = approachCell(move.from)
        if not target then return end

        -- Waiting for the chest lock: keep the request alive, park away.
        if gate and gate.chestPosition == move.from and not gate.granted then
            waitForChest(move.from)
            return
        end

        -- Granted: walk back from the park spot to the chest.
        if gate and gate.chestPosition == move.from and gate.parked then
            if returnToChest(move.from) then return end
        end

        if adjacentTo(move.from) then
            if not gate then
                gate = { chestPosition = move.from, granted = false, requestedAt = 0, parked = false }
                sendToServer({ type = "CHEST_ACCESS", action = "request", chestPosition = move.from })
                return
            end
            if not gate.granted then
                return
            end
            local side = faceChest(move.from)
            job.carry = side and takeItem(job.item, move.amount, side) or 0
            job.taken = job.taken + job.carry
            job.lastFrom = move.from
            releaseChest()
            jobPhase = "deliver"
            stuckCounter = 0
            resetNavigation()
            statusText = "Delivering " .. tostring(job.item)
        else
            if not stepToward(target) then
                stuckCounter = stuckCounter + 1
            else
                stuckCounter = 0
            end
            if stuckCounter > 60 or detectLoop() then
                abortJob(stuckCounter > 60 and "Stuck" or "Looped")
            end
        end
        local doneMoves = job.moveIndex - 1
        progress = #job.moves > 0 and math.floor(doneMoves / #job.moves * 100) or 0
    else
        -- Phase 2: go to the destination chest and deposit.
        local target = approachCell(move.to)
        if not target then return end

        -- Waiting for the chest lock: keep the request alive, park away.
        if gate and gate.chestPosition == move.to and not gate.granted then
            waitForChest(move.to)
            return
        end

        -- Granted: walk back from the park spot to the chest.
        if gate and gate.chestPosition == move.to and gate.parked then
            if returnToChest(move.to) then return end
        end

        if adjacentTo(move.to) then
            if not gate then
                gate = { chestPosition = move.to, granted = false, requestedAt = 0, parked = false }
                sendToServer({ type = "CHEST_ACCESS", action = "request", chestPosition = move.to })
                return
            end
            if not gate.granted then
                return
            end
            local side = faceChest(move.to)
            local deposited = side and depositItem(job.item, job.carry, side) or 0
            job.deposited = job.deposited + deposited
            job.lastTo = move.to
            job.carry = 0
            releaseChest()
            job.moveIndex = job.moveIndex + 1
            jobPhase = "collect"
            stuckCounter = 0
            resetNavigation()
            statusText = "Collecting " .. tostring(job.item)
        else
            if not stepToward(target) then
                stuckCounter = stuckCounter + 1
            else
                stuckCounter = 0
            end
            if stuckCounter > 60 or detectLoop() then
                abortJob(stuckCounter > 60 and "Stuck" or "Looped")
            end
        end
    end
end

-- ---------------------------------------------------------------------------
-- Work state machine
-- ---------------------------------------------------------------------------

local function workStep()
    local fuel = fuelNumber()

    if (taskState == "idle" or taskState == "assigned") and fuel ~= nil then
        if shouldRefuel() then
            taskState = "refueling"
            statusText = "Heading to refuel"
            refuel = nil
            lastRefuelRequest = 0
        end
    end

    if taskState == "assigned" then
        jobStep()
    elseif taskState == "refueling" then
        refuelStep()
    elseif taskState == "waiting" then
        if waitTarget and position then
            local arrived = position.x == waitTarget.x
                and position.y == waitTarget.y
                and position.z == waitTarget.z
            if not arrived then
                stepToward(waitTarget)
            elseif not waitReported then
                waitReported = true
                sendToServer({
                    type = "REFUEL_WAIT",
                    chestId = waitChestId,
                    chestPosition = waitChestPosition
                })
            end
        end
    end
end

-- ---------------------------------------------------------------------------
-- Main loop
-- ---------------------------------------------------------------------------

term.clear()
term.setCursorPos(1, 1)
print("CC_RobotNet supply_worker")

position = gpsLocate(5)
if position then
    print("GPS: " .. position.x .. "," .. position.y .. "," .. position.z)
    if calibrateFacing() then
        print("Facing calibrated")
    else
        print("Facing unknown, assuming east")
    end
else
    print("GPS: no fix yet")
end

while true do
    local sender, message = rednet.receive(protocol, 0.1)
    if sender then
        handleMessage(sender, message)
    end

    if serverId == nil and now() - lastHello > 5 then
        lastHello = now()
        rednet.broadcast({
            type = "HELLO",
            role = role,
            name = os.getComputerLabel() or nil
        }, protocol)
    end

    -- Periodic GPS re-fix to correct drift, and facing calibration retry.
    -- The timestamp updates even on failure: without a fix, hammering
    -- gps.locate would block the receiver and swallow incoming messages.
    if now() - lastGpsFix > 30 then
        lastGpsFix = now()
        local fix = gpsLocate(3)
        if fix then
            position = fix
        end
        if not facingKnown then
            calibrateFacing()
        end
    end

    workStep()
    recordPosition()

    if now() - lastTelemetry > 5 then
        sendTelemetry()
    end

    if now() - lastChestAsk > 30 then
        lastChestAsk = now()
        sendToServer({ type = "NEAREST_CHEST_REQUEST" })
    end
end
