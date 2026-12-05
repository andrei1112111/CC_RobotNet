local Utils = dofile("/CC_RobotNet/hub/lib/utils.lua")

local Scheduler = {}
Scheduler.__index = Scheduler

local USER_PRIORITY = 6
local DISTRIBUTE_PRIORITY = 3
local REFILL_PRIORITY = 10
local COAL = "minecraft:coal"

function Scheduler.new(config, state, robotnet, chests, taskInstances)
    return setmetatable({
        config = config,
        state = state,
        robotnet = robotnet,
        chests = chests,
        taskInstances = taskInstances
    }, Scheduler)
end

function Scheduler:getSystemTask(taskId)
    for _, task in ipairs(self.state.systemTasks or {}) do
        if task.id == taskId then return task end
    end
    return nil
end

function Scheduler:roleForKind(kind)
    if kind == "goTo" then return "goTo_worker" end
    return "supply_worker"
end

-- ---------------------------------------------------------------------------
-- System task building
-- ---------------------------------------------------------------------------

-- Remove stale tasks and create newly needed ones (refill / distribution).
-- The plan is built on projected coal counts that include in-flight moves,
-- so the fleet settles instead of shuttling coal back and forth.
function Scheduler:rebuild()
    local tasks = self.state.systemTasks
    local refillThreshold = self.config.fuelTakeLimit * self.config.fuelRefillThreshold

    -- Projected coal per fuel chest: the last known count plus the moves of
    -- tasks that are already being executed.
    local projected = {}
    for _, chest in pairs(self.state.chests) do
        if self.chests:effectiveKind(chest) == "fuel" then
            projected[chest.id] = self.chests:coal(chest)
        end
    end
    for _, task in ipairs(tasks) do
        if task.assignedTo then
            for _, move in ipairs(task.moves or {}) do
                projected[move.fromId] = (projected[move.fromId] or 0) - (move.amount or 0)
                projected[move.toId] = (projected[move.toId] or 0) + (move.amount or 0)
            end
        end
    end

    local wanted = {}

    -- Refill: an almost-empty chest takes up to fuelTakeLimit from the
    -- richest chests, each source keeping at least the threshold itself.
    for _, chest in pairs(self.state.chests) do
        if self.chests:effectiveKind(chest) == "fuel" then
            local shortfall = refillThreshold - (projected[chest.id] or 0)
            if shortfall > 0 then
                local moves = {}
                local need = math.min(self.config.fuelTakeLimit, shortfall)
                for _, source in ipairs(self.chests:fuelSources(chest.id)) do
                    if need <= 0 then break end
                    local surplus = (projected[source.id] or 0) - refillThreshold
                    if surplus > 0 then
                        local amount = math.min(need, surplus)
                        moves[#moves + 1] = {
                            fromId = source.id,
                            from = source.position,
                            toId = chest.id,
                            to = chest.position,
                            amount = amount
                        }
                        projected[source.id] = projected[source.id] - amount
                        projected[chest.id] = projected[chest.id] + amount
                        need = need - amount
                    end
                end
                if #moves > 0 then
                    wanted[#wanted + 1] = {
                        kind = "refillChest",
                        chestId = chest.id,
                        priority = REFILL_PRIORITY,
                        moves = moves
                    }
                end
            end
        end
    end

    -- Distribution: balance the projected counts (priority 3).
    local plan = self.chests:distributionPlan(projected)
    for _, move in ipairs(plan) do
        wanted[#wanted + 1] = {
            kind = "distributeFuel",
            fromId = move.from,
            toId = move.to,
            amount = move.amount,
            priority = DISTRIBUTE_PRIORITY
        }
    end

    local function sameTask(task, wish)
        if task.kind ~= wish.kind then return false end
        if wish.kind == "refillChest" then
            return task.chestId == wish.chestId
        end
        return task.fromId == wish.fromId and task.toId == wish.toId
    end

    -- Drop unassigned tasks that are no longer wanted. Assigned tasks stay
    -- until the worker reports them done.
    for i = #tasks, 1, -1 do
        local task = tasks[i]
        local keep = task.assignedTo ~= nil
        if not keep then
            for _, wish in ipairs(wanted) do
                if sameTask(task, wish) then keep = true break end
            end
        end
        if not keep then table.remove(tasks, i) end
    end

    -- Add tasks that do not exist yet.
    for _, wish in ipairs(wanted) do
        local exists = false
        for _, task in ipairs(tasks) do
            if sameTask(task, wish) then exists = true break end
        end
        if not exists then
            local number = self.state.nextSystemTaskNumber
            self.state.nextSystemTaskNumber = number + 1
            tasks[#tasks + 1] = {
                id = string.format("sys-%06d", number),
                kind = wish.kind,
                priority = wish.priority,
                chestId = wish.chestId,
                fromId = wish.fromId,
                toId = wish.toId,
                amount = wish.amount,
                moves = wish.moves,
                assignedTo = nil,
                createdAt = Utils.now()
            }
        end
    end
end

-- ---------------------------------------------------------------------------
-- Assignment
-- ---------------------------------------------------------------------------

function Scheduler:userTaskPriority(instance)
    local priority = instance and instance.args and tonumber(instance.args.priority)
    if not priority or priority ~= priority then return USER_PRIORITY end
    return priority
end

function Scheduler:taskForTurtle(turtle)
    if turtle.taskId then
        local instance = self.taskInstances:getById(turtle.taskId)
        return instance, self:userTaskPriority(instance)
    end
    if turtle.systemTaskId then
        local task = self:getSystemTask(turtle.systemTaskId)
        return task, task and task.priority or 0
    end
    return nil, 0
end

-- Free the turtle from its current work; unfinished user tasks go back to the
-- queue (they always restart from the beginning).
function Scheduler:releaseTurtle(turtle)
    if turtle.taskId then
        local instance = self.taskInstances:getById(turtle.taskId)
        if instance and instance.state ~= "completed" and instance.state ~= "done" then
            instance.state = "queued"
        end
        turtle.taskId = nil
    end
    if turtle.systemTaskId then
        local task = self:getSystemTask(turtle.systemTaskId)
        if task then task.assignedTo = nil end
        turtle.systemTaskId = nil
    end
    turtle.taskState = "idle"
    turtle.progress = nil
    turtle.currentPriority = 0
end

-- Pick a worker for a task: idle turtle of the needed role first, then any
-- idle turtle, then turtles doing strictly lower-priority work.
function Scheduler:findWorker(neededRole, priority)
    local best, bestScore = nil, -1

    for _, turtle in pairs(self.state.turtles or {}) do
        if turtle.role ~= "chest_reviewer" then
            local _, currentPriority = self:taskForTurtle(turtle)
            local busy = turtle.taskId ~= nil or turtle.systemTaskId ~= nil

            local score = -1
            if not busy then
                if turtle.role == neededRole then
                    score = 4
                elseif turtle.role == "boot" then
                    score = 2
                else
                    score = 1
                end
            elseif currentPriority < priority then
                if turtle.role == neededRole then
                    score = 3
                else
                    score = 1
                end
            end

            if score > bestScore then
                best, bestScore = turtle, score
            end
        end
    end

    return best
end

function Scheduler:entryForTurtle(turtle)
    if turtle.taskId then
        local instance = self.taskInstances:getById(turtle.taskId)
        if instance then
            return {
                task = instance,
                priority = self:userTaskPriority(instance),
                kind = instance.definitionId,
                instanceId = instance.id
            }
        end
    end
    if turtle.systemTaskId then
        local task = self:getSystemTask(turtle.systemTaskId)
        if task then
            return { task = task, priority = task.priority, kind = task.kind }
        end
    end
    return nil
end

function Scheduler:assign(entry)
    local turtle = self:findWorker(self:roleForKind(entry.kind), entry.priority)
    if not turtle then return false end

    self:releaseTurtle(turtle)
    turtle.currentPriority = entry.priority

    if entry.instanceId then
        local instance = self.taskInstances:getById(entry.instanceId)
        if instance then
            instance.state = "assigned"
            turtle.taskId = entry.instanceId
        end
    else
        entry.task.assignedTo = turtle.computerId
        turtle.systemTaskId = entry.task.id
    end

    local neededRole = self:roleForKind(entry.kind)
    if turtle.role ~= neededRole then
        -- The turtle reboots with the new role and re-reports via HELLO;
        -- the task is sent again from onHello.
        print("[scheduler] REFORMAT " .. tostring(turtle.name) .. " -> " .. neededRole)
        self.robotnet:sendReformat(turtle.computerId, neededRole)
        turtle.role = neededRole
        turtle.taskState = "reformatting"
        return true
    end

    print("[scheduler] assign " .. tostring(entry.kind) .. " p" .. tostring(entry.priority) .. " to " .. tostring(turtle.name))
    self:sendTaskToTurtle(turtle, entry)
    return true
end

function Scheduler:sendTaskToTurtle(turtle, entry)
    if entry.instanceId then
        local instance = self.taskInstances:getById(entry.instanceId)
        if not instance then return end

        if instance.definitionId == "goTo" then
            self.robotnet:sendAssign(turtle.computerId, "goTo", instance.label, instance.id, {
                position = {
                    x = tonumber(instance.args.x),
                    y = tonumber(instance.args.y),
                    z = tonumber(instance.args.z)
                }
            })
        else
            local job = self:supplyMoves(instance)
            if #(job.moves or {}) == 0 then
                instance.state = "completed"
                instance.statusText = "Nothing to do"
                turtle.taskId = nil
                turtle.taskState = "idle"
                turtle.currentPriority = 0
                return
            end
            self:sendSupplyJob(turtle, job)
        end
        turtle.taskState = "assigned"
        return
    end

    local task = entry.task
    if task.kind == "refillChest" then
        local chest = self.chests:getById(task.chestId)
        if not chest then return end
        local moves = {}
        for _, move in ipairs(task.moves or {}) do
            moves[#moves + 1] = { from = move.from, to = move.to, amount = move.amount }
        end
        if #moves == 0 then
            -- Sources disappeared: drop the task, it will be rebuilt when needed.
            task.assignedTo = nil
            turtle.systemTaskId = nil
            turtle.taskState = "idle"
            turtle.currentPriority = 0
            for i, t in ipairs(self.state.systemTasks) do
                if t.id == task.id then
                    table.remove(self.state.systemTasks, i)
                    break
                end
            end
            return
        end
        self:sendSupplyJob(turtle, {
            taskId = task.id,
            kind = "refillChest",
            item = COAL,
            moves = moves
        })
    elseif task.kind == "distributeFuel" then
        local from = self.chests:getById(task.fromId)
        local to = self.chests:getById(task.toId)
        if not from or not to then return end
        self:sendSupplyJob(turtle, {
            taskId = task.id,
            kind = "distributeFuel",
            item = COAL,
            moves = { { from = from.position, to = to.position, amount = task.amount } }
        })
    end
    turtle.taskState = "assigned"
end

function Scheduler:sendSupplyJob(turtle, job)
    self.robotnet:sendAssign(turtle.computerId, "supply", "supply", job.taskId, {
        item = job.item,
        moves = job.moves or {}
    })
end

-- Build moves for a user supply task instance.
function Scheduler:supplyMoves(instance)
    local args = instance.args or {}
    if args.type == "fuel" then
        -- One-shot balancing run across the fuel network.
        local moves = {}
        local plan = self.chests:distributionPlan()
        for _, move in ipairs(plan) do
            local from = self.chests:getById(move.from)
            local to = self.chests:getById(move.to)
            if from and to then
                moves[#moves + 1] = { from = from.position, to = to.position, amount = move.amount }
            end
        end
        return { taskId = instance.id, kind = "supply", item = COAL, moves = moves }
    end

    local destination = {
        x = tonumber(args.x),
        y = tonumber(args.y),
        z = tonumber(args.z)
    }
    local moves = {}
    local need = tonumber(args.count) or 0
    for _, source in ipairs(self.chests:itemSources(args.item)) do
        if need <= 0 then break end
        local amount = math.min(need, source.amount)
        moves[#moves + 1] = { from = source.position, to = destination, amount = amount }
        need = need - amount
    end
    return { taskId = instance.id, kind = "supply", item = args.item, moves = moves }
end

-- ---------------------------------------------------------------------------
-- Reconcile loop
-- ---------------------------------------------------------------------------

function Scheduler:reconcile()
    self.chests:pruneStale(Utils.now())
    self:rebuild()

    -- Release chest locks whose holder has gone silent, and grant the next
    -- turtle in the queue.
    local now = Utils.now()
    for key, lock in pairs(self.state.chestLocks or {}) do
        if lock.holder then
            local holder = self.state.turtles and self.state.turtles[tostring(lock.holder)]
            local reference = holder and (holder.lastMessageAt or holder.registeredAt)
            if not holder or not reference or now - reference > 60 then
                lock.holder = nil
                while #lock.queue > 0 do
                    local nextId = table.remove(lock.queue, 1)
                    local nextTurtle = self.state.turtles and self.state.turtles[tostring(nextId)]
                    if nextTurtle then
                        lock.holder = nextId
                        self.robotnet:sendChestGrant(nextTurtle.computerId, lock.position)
                        break
                    end
                end
            end
        end
    end

    -- Self-healing: a turtle whose role does not match its assigned task
    -- (the first REFORMAT may have been lost) gets the command again.
    local now = Utils.now()
    for _, turtle in pairs(self.state.turtles or {}) do
        if turtle.role ~= "chest_reviewer" and turtle.role ~= "boot" then
            local entry = self:entryForTurtle(turtle)
            if entry then
                local neededRole = self:roleForKind(entry.kind)
                if turtle.role ~= neededRole and now - (turtle.lastReformatAt or 0) > 30 then
                    print("[scheduler] retry REFORMAT " .. tostring(turtle.name) .. " -> " .. neededRole)
                    self.robotnet:sendReformat(turtle.computerId, neededRole)
                    turtle.lastReformatAt = now
                    turtle.role = neededRole
                    turtle.taskState = "reformatting"
                end
            end
        end
    end

    local pending = {}
    for _, task in ipairs(self.state.systemTasks) do
        if task.assignedTo == nil then
            pending[#pending + 1] = { task = task, priority = task.priority, kind = task.kind }
        end
    end
    for _, instance in ipairs(self.taskInstances:getAll()) do
        if instance.state == "queued" then
            pending[#pending + 1] = {
                task = instance,
                priority = self:userTaskPriority(instance),
                kind = instance.definitionId,
                instanceId = instance.id
            }
        end
    end

    table.sort(pending, function(a, b) return a.priority > b.priority end)

    for _, entry in ipairs(pending) do
        self:assign(entry)
    end
end

-- ---------------------------------------------------------------------------
-- Events
-- ---------------------------------------------------------------------------

function Scheduler:onHello(turtle)
    if turtle.role == "boot" then
        local role = "goTo_worker"
        for _, task in ipairs(self.state.systemTasks) do
            if task.assignedTo == nil and task.kind == "refillChest" then
                role = "supply_worker"
                break
            end
        end
        self.robotnet:sendReformat(turtle.computerId, role)
        turtle.role = role
        turtle.taskState = "reformatting"
        return
    end

    local entry = self:entryForTurtle(turtle)
    if entry then
        local neededRole = self:roleForKind(entry.kind)
        if turtle.role ~= neededRole then
            -- The previous REFORMAT did not land: send it again.
            self.robotnet:sendReformat(turtle.computerId, neededRole)
            turtle.role = neededRole
            turtle.taskState = "reformatting"
        else
            self:sendTaskToTurtle(turtle, entry)
        end
    else
        turtle.taskState = "idle"
    end
end

function Scheduler:onTaskCompleted(turtle)
    if turtle.taskId then
        local instance = self.taskInstances:getById(turtle.taskId)
        if instance then
            instance.state = "completed"
            instance.statusText = "Done"
        end
    end
    if turtle.systemTaskId then
        local task = self:getSystemTask(turtle.systemTaskId)
        if task then task.assignedTo = nil end
    end
    turtle.taskId = nil
    turtle.systemTaskId = nil
    turtle.currentPriority = 0
    turtle.taskState = "idle"
    turtle.progress = nil
    self:reconcile()
end

function Scheduler:onTaskFailed(turtle, statusText)
    if turtle.taskId then
        local instance = self.taskInstances:getById(turtle.taskId)
        if instance then
            instance.state = "failed"
            instance.statusText = statusText or "Failed"
        end
    end
    if turtle.systemTaskId then
        local task = self:getSystemTask(turtle.systemTaskId)
        if task then task.assignedTo = nil end
    end
    turtle.taskId = nil
    turtle.systemTaskId = nil
    turtle.currentPriority = 0
    turtle.taskState = "idle"
    turtle.progress = nil
end

function Scheduler:handleFuelRequest(turtle, reason)
    local chest = turtle.position and self.chests:nearestFuelChest(turtle.position, 1) or nil
    if chest then
        local allow = math.min(self.config.fuelTakeLimit, self.chests:coal(chest))
        self.robotnet:sendFuelAllow(turtle.computerId, true, chest.position, allow, nil, chest.id)
        turtle.refuelChestId = chest.id
    else
        self.robotnet:sendFuelAllow(turtle.computerId, false)
    end
end

function Scheduler:handleRefuelResult(turtle, message)
    if type(message.chestPosition) == "table" then
        self.chests:takeFuel(message.chestPosition, tonumber(message.taken) or 0)
    end
    if not message.success then
        turtle.waitingAtChestId = message.chestId or turtle.refuelChestId
    else
        turtle.waitingAtChestId = nil
        turtle.refuelChestId = nil
    end
    self:reconcile()
end

function Scheduler:handleRefuelWait(turtle, message)
    turtle.waitingAtChestId = message.chestId
    turtle.taskState = "refueling"
end

function Scheduler:handleNearestChestRequest(turtle)
    local chest, distance = self.chests:nearestFuelChest(turtle.position, 1)
    if chest then
        self.robotnet:sendNearestChest(turtle.computerId, chest.position, distance)
    end
end

function Scheduler:handleSupplyResult(turtle, message)
    if type(message.toPosition) == "table" and type(message.item) == "string" then
        self.chests:addItems(message.toPosition, message.item, tonumber(message.deposited) or 0)
    end
    if type(message.fromPosition) == "table" and type(message.item) == "string" then
        self.chests:takeItems(message.fromPosition, message.item, tonumber(message.taken) or 0)
    end
    if message.failed then
        self:onTaskFailed(turtle, message.reason or "Failed")
    else
        self:onTaskCompleted(turtle)
    end
    if type(message.toPosition) == "table" then
        self:notifyWaitingRefuelers(message.toPosition)
    end
end

-- Wake turtles queued for refuel at a chest once it has coal again.
function Scheduler:notifyWaitingRefuelers(chestPosition)
    local chest = self.chests:getByKey(self.chests.positionKey(chestPosition))
    if not chest then return end
    local coal = self.chests:coal(chest)
    if coal <= 0 then return end

    local allow = math.min(self.config.fuelTakeLimit, coal)
    for _, turtle in pairs(self.state.turtles or {}) do
        if turtle.waitingAtChestId == chest.id then
            self.robotnet:sendRetryRefuel(turtle.computerId, chest.position, allow, chest.id)
            turtle.waitingAtChestId = nil
        end
    end
end

-- Chest access queue: one turtle at a time per chest. Others wait and are
-- granted access in order when the holder releases.
function Scheduler:handleChestAccess(turtle, message)
    local position = message.chestPosition
    if type(position) ~= "table" then return end
    local key = self.chests.positionKey(position)
    if not key then return end

    local locks = self.state.chestLocks or {}
    local lock = locks[key]
    if not lock then
        lock = { holder = nil, queue = {}, position = position }
        locks[key] = lock
        self.state.chestLocks = locks
    end

    local function grantNext()
        while #lock.queue > 0 do
            local nextId = table.remove(lock.queue, 1)
            local nextTurtle = self.state.turtles and self.state.turtles[tostring(nextId)]
            if nextTurtle then
                lock.holder = nextId
                self.robotnet:sendChestGrant(nextTurtle.computerId, position)
                return
            end
        end
    end

    if message.action == "release" then
        if lock.holder == turtle.computerId then
            lock.holder = nil
            grantNext()
        end
        return
    end

    -- request
    if lock.holder == nil or lock.holder == turtle.computerId then
        lock.holder = turtle.computerId
        self.robotnet:sendChestGrant(turtle.computerId, position)
    else
        local queued = false
        for _, id in ipairs(lock.queue) do
            if id == turtle.computerId then queued = true break end
        end
        if not queued then
            lock.queue[#lock.queue + 1] = turtle.computerId
        end
        self.robotnet:sendChestWait(turtle.computerId, position)
    end
end

-- Manual reset: drop every system task and unassign the turtles working on
-- them. The next rebuild recreates only what the current chest state needs.
function Scheduler:resetSystemTasks()
    for _, turtle in pairs(self.state.turtles or {}) do
        if turtle.systemTaskId then
            self.robotnet:sendCancel(turtle.computerId)
            turtle.systemTaskId = nil
            turtle.currentPriority = 0
            turtle.taskState = "idle"
            turtle.progress = nil
        end
    end
    self.state.systemTasks = {}
    print("[scheduler] system tasks reset")
    self:rebuild()
end

function Scheduler:runLoop()
    while true do
        sleep(self.config.schedulerTickSeconds)
        local ok, err = pcall(self.reconcile, self)
        if not ok then
            printError("[scheduler] " .. tostring(err))
        end
    end
end

return Scheduler
