local CC_RobotNet = {}
CC_RobotNet.__index = CC_RobotNet

local function turtleKey(computerId)
    return tostring(computerId)
end

local function cleanPosition(position)
    if type(position) ~= "table" then return nil end
    local x, y, z = position.x, position.y, position.z
    if not (type(x) == "number" and type(y) == "number" and type(z) == "number") then
        return nil
    end
    if x ~= x or y ~= y or z ~= z then return nil end
    if x == math.huge or x == -math.huge or y == math.huge or y == -math.huge
        or z == math.huge or z == -math.huge then
        return nil
    end
    return { x = x, y = y, z = z }
end

local function openAllModems()
    local opened = 0
    for _, name in ipairs(peripheral.getNames()) do
        if peripheral.getType(name) == "modem" then
            local ok = pcall(rednet.open, name)
            if ok then opened = opened + 1 end
        end
    end
    return opened
end

function CC_RobotNet.new(config, state, store)
    return setmetatable({ config = config, state = state, store = store }, CC_RobotNet)
end

function CC_RobotNet:openNetwork()
    local count = openAllModems()
    if count == 0 then
        error("No modem peripheral found. Attach a modem to the hub computer.")
    end

    rednet.host(self.config.protocol, "CC_RobotNet-hub")
    print("[network] Rednet opened on " .. tostring(count) .. " modem(s)")
end

function CC_RobotNet:getTurtle(computerId, message)
    local key = turtleKey(computerId)
    local turtle = self.state.turtles[key]
    local now = os.epoch and (os.epoch("utc") / 1000) or os.clock()

    if not turtle then
        local reportedName = type(message) == "table" and (message.name or message.label) or nil
        turtle = {
            computerId = computerId,
            name = type(reportedName) == "string" and reportedName ~= "" and reportedName or ("turtle-" .. key),
            role = nil,
            registeredAt = now,
            lastMessageAt = now,
            lastTelemetryAt = nil,
            lastPingAt = nil,
            lastPongAt = nil,
            pingState = "waiting",
            pendingPingNonce = nil,
            taskId = nil,
            systemTaskId = nil,
            currentPriority = 0,
            waitingAtChestId = nil,
            refuelChestId = nil,
            taskState = "uninitialised",
            progress = nil,
            statusText = "Awaiting task assignment",
            position = nil,
            canReturnHome = nil
        }
        self.state.turtles[key] = turtle
    end

    turtle.lastMessageAt = now
    if type(message) == "table" then
        local reportedName = message.name or message.label
        if type(reportedName) == "string" and reportedName ~= "" then
            turtle.name = reportedName
        end
    end

    return turtle
end

function CC_RobotNet:sendWelcome(computerId, turtle)
    rednet.send(computerId, {
        type = "WELCOME",
        serverId = os.getComputerID(),
        serverName = self.config.serverName,
        turtleId = computerId,
        protocolVersion = 1
    }, self.config.protocol)
end

function CC_RobotNet:handleMessage(computerId, message)
    if type(message) ~= "table" or type(message.type) ~= "string" then
        return
    end

    local messageType = message.type

    if messageType == "HELLO" then
        local turtle = self:getTurtle(computerId, message)
        if type(message.role) == "string" then
            turtle.role = message.role
        end
        self:sendWelcome(computerId, turtle)
        print("[CC_RobotNet] Registered " .. turtle.name .. " (#" .. tostring(computerId) .. ") role=" .. tostring(turtle.role or "unknown"))

        if turtle.role == "chest_reviewer" then
            -- Reviewers are not part of the worker fleet; register the chest.
            if self.chests then
                self.chests:register(computerId, message.position, message.chestPosition, message.name)
            end
        elseif self.scheduler then
            self.scheduler:onHello(turtle)
        end
        return
    end

    local turtle = self.state.turtles[turtleKey(computerId)]
    if not turtle then
        -- A well-behaved client sends HELLO first. Do not silently register
        -- unknown senders based only on telemetry or PONG packets.
        return
    end

    local now = os.epoch and (os.epoch("utc") / 1000) or os.clock()
    turtle.lastMessageAt = now

    if messageType == "PONG" then
        if message.nonce ~= nil and message.nonce == turtle.pendingPingNonce then
            turtle.lastPongAt = now
            turtle.pingState = "ok"
            turtle.pendingPingNonce = nil
        end
        return
    end

    if messageType == "FUEL_REQUEST" then
        if self.scheduler then self.scheduler:handleFuelRequest(turtle, message.reason) end
        return
    end

    if messageType == "REFUEL_RESULT" then
        if self.scheduler then self.scheduler:handleRefuelResult(turtle, message) end
        return
    end

    if messageType == "REFUEL_WAIT" then
        if self.scheduler then self.scheduler:handleRefuelWait(turtle, message) end
        return
    end

    if messageType == "NEAREST_CHEST_REQUEST" then
        if self.scheduler then self.scheduler:handleNearestChestRequest(turtle) end
        return
    end

    if messageType == "CHEST_REPORT" then
        if self.chests then self.chests:updateReport(computerId, message) end
        return
    end

    if messageType == "CHEST_ACCESS" then
        if self.scheduler then self.scheduler:handleChestAccess(turtle, message) end
        return
    end

    if messageType == "SUPPLY_RESULT" then
        if self.scheduler then self.scheduler:handleSupplyResult(turtle, message) end
        return
    end

    if messageType == "TELEMETRY" then
        turtle.lastTelemetryAt = now

        if type(message.taskId) == "string" and message.taskId ~= "" then
            -- System task ids start with "sys-"; only user task ids are
            -- stored in turtle.taskId.
            if message.taskId:sub(1, 4) ~= "sys-" then
                turtle.taskId = message.taskId
            end
        else
            turtle.taskId = nil
        end

        if type(message.taskState) == "string" then
            turtle.taskState = message.taskState
        end

        if type(message.progress) == "number" and message.progress == message.progress then
            turtle.progress = math.max(0, math.min(100, message.progress))
        elseif message.progress == false then
            turtle.progress = nil
        end

        if type(message.statusText) == "string" then
            turtle.statusText = message.statusText
        end

        local position = cleanPosition(message.position)
        if position then
            turtle.position = position
            turtle.positionSource = type(message.positionSource) == "string" and message.positionSource or "gps"
            turtle.positionUpdatedAt = now
        end

        if type(message.canReturnHome) == "boolean" then
            turtle.canReturnHome = message.canReturnHome
        end

        if type(message.heading) == "string" then
            turtle.heading = message.heading
        end
        if type(message.fuel) == "number" then
            turtle.fuel = message.fuel
        end
        if type(message.fuelLimit) == "number" then
            turtle.fuelLimit = message.fuelLimit
        end
        if type(message.role) == "string" then
            turtle.role = message.role
        end

        if message.taskState == "completed" and self.scheduler then
            self.scheduler:onTaskCompleted(turtle)
        elseif message.taskState == "failed" and self.scheduler then
            self.scheduler:onTaskFailed(turtle, message.statusText)
        end
        return
    end
end

function CC_RobotNet:receiveLoop()
    while true do
        local sender, message = rednet.receive(self.config.protocol, 1)
        if sender then
            self:handleMessage(sender, message)
        end
    end
end

function CC_RobotNet:pingLoop()
    while true do
        local now = os.epoch and (os.epoch("utc") / 1000) or os.clock()

        for key, turtle in pairs(self.state.turtles) do
            local computerId = tonumber(key)
            if computerId then
                self.state.pingCounter = self.state.pingCounter + 1
                local nonce = tostring(os.getComputerID()) .. ":" .. tostring(self.state.pingCounter)
                turtle.lastPingAt = now
                turtle.pendingPingNonce = nonce
                turtle.pingState = "waiting"
                rednet.send(computerId, {
                    type = "PING",
                    nonce = nonce,
                    sentAt = now
                }, self.config.protocol)
            end
        end

        sleep(self.config.pingIntervalSeconds)
    end
end

function CC_RobotNet:getHealth(turtle, now)
    now = now or (os.epoch and (os.epoch("utc") / 1000) or os.clock())

    if turtle.canReturnHome == false then
        return "red", "Cannot return home"
    end

    local reference = turtle.lastPongAt or turtle.registeredAt or now
    local age = math.max(0, now - reference)
    if age >= self.config.offlineAfterSeconds then
        return "red", "No Ping response " .. tostring(math.floor(age)) .. "s"
    end

    if turtle.pingState == "ok" and turtle.lastPongAt
        and (not turtle.lastPingAt or turtle.lastPongAt >= turtle.lastPingAt) then
        return "green", "Ping OK"
    end

    return "yellow", "Waiting for Ping"
end

function CC_RobotNet:saveLoop()
    while true do
        sleep(self.config.saveIntervalSeconds)
        local ok, err = self.store:save()
        if not ok then
            printError("[storage] Could not save server state: " .. tostring(err))
        end
    end
end

function CC_RobotNet:sendAssign(computerId, kind, label, taskId, data)
    rednet.send(computerId, {
        type = "ASSIGN_TASK",
        taskId = taskId,
        kind = kind,
        label = label,
        data = data or {}
    }, self.config.protocol)
end

function CC_RobotNet:sendReformat(computerId, role)
    rednet.send(computerId, {
        type = "REFORMAT",
        role = role
    }, self.config.protocol)
end

function CC_RobotNet:sendFuelAllow(computerId, ok, position, limit, reason, chestId)
    rednet.send(computerId, {
        type = "FUEL_ALLOW",
        ok = ok,
        position = position,
        limit = limit,
        reason = reason,
        chestId = chestId
    }, self.config.protocol)
end

function CC_RobotNet:sendNearestChest(computerId, position, distance)
    rednet.send(computerId, {
        type = "NEAREST_CHEST",
        position = position,
        distance = distance
    }, self.config.protocol)
end

function CC_RobotNet:sendRetryRefuel(computerId, position, limit, chestId)
    rednet.send(computerId, {
        type = "RETRY_REFUEL",
        position = position,
        limit = limit,
        chestId = chestId
    }, self.config.protocol)
end

function CC_RobotNet:sendCancel(computerId)
    rednet.send(computerId, {
        type = "CANCEL_TASK"
    }, self.config.protocol)
end

function CC_RobotNet:sendChestGrant(computerId, chestPosition)
    rednet.send(computerId, {
        type = "CHEST_GRANT",
        chestPosition = chestPosition
    }, self.config.protocol)
end

function CC_RobotNet:sendChestWait(computerId, chestPosition)
    rednet.send(computerId, {
        type = "CHEST_WAIT",
        chestPosition = chestPosition
    }, self.config.protocol)
end

return CC_RobotNet
