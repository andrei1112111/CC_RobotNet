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
            registeredAt = now,
            lastMessageAt = now,
            lastTelemetryAt = nil,
            lastPingAt = nil,
            lastPongAt = nil,
            pingState = "waiting",
            pendingPingNonce = nil,
            taskId = nil,
            taskState = "uninitialised",
            progress = nil,
            statusText = "Ожидает назначения задачи",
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
        self:sendWelcome(computerId, turtle)
        print("[CC_RobotNet] Registered " .. turtle.name .. " (#" .. tostring(computerId) .. ")")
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

    if messageType == "TELEMETRY" then
        turtle.lastTelemetryAt = now

        if type(message.taskId) == "string" and message.taskId ~= "" then
            turtle.taskId = message.taskId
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

return CC_RobotNet
