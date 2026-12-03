local Utils = dofile("/CC_RobotNet/hub/lib/utils.lua")

local TaskInstances = {}
TaskInstances.__index = TaskInstances

function TaskInstances.new(config, state, catalog, store)
    if type(state.taskInstances) ~= "table" then state.taskInstances = {} end
    if type(state.nextTaskNumber) ~= "number" or state.nextTaskNumber < 1 then
        state.nextTaskNumber = 1
    end
    return setmetatable({
        config = config,
        state = state,
        catalog = catalog,
        store = store
    }, TaskInstances)
end

function TaskInstances:getAll()
    local tasks = self.state.taskInstances or {}
    table.sort(tasks, function(a, b)
        return (a.createdAt or 0) > (b.createdAt or 0)
    end)
    return tasks
end

function TaskInstances:getById(instanceId)
    if type(instanceId) ~= "string" then return nil end
    for _, task in ipairs(self.state.taskInstances or {}) do
        if task.id == instanceId then return task end
    end
    return nil
end

function TaskInstances:create(definitionId, args)
    local definition = self.catalog:getById(definitionId)
    if not definition then
        return nil, "Unknown template id: " .. tostring(definitionId)
    end

    local sequence = self.state.nextTaskNumber
    self.state.nextTaskNumber = sequence + 1
    local instanceId = string.format("task-%06d", sequence)

    local instance = {
        id = instanceId,
        definitionId = definition.id,
        label = definition.label,
        description = definition.description,
        args = args or {},
        createdAt = Utils.now(),
        state = "queued",
        statusText = "Awaiting worker assignment"
    }

    self.state.taskInstances[#self.state.taskInstances + 1] = instance

    if self.store then
        local saved, saveError = self.store:save()
        if not saved then
            return instance, saveError
        end
    end

    return instance
end

-- Delete a task instance and free any turtle working on it.
function TaskInstances:remove(instanceId)
    local index = nil
    for i, task in ipairs(self.state.taskInstances or {}) do
        if task.id == instanceId then
            index = i
            break
        end
    end
    if not index then return false, "Unknown task" end

    table.remove(self.state.taskInstances, index)

    for _, turtle in pairs(self.state.turtles or {}) do
        if turtle.taskId == instanceId then
            turtle.taskId = nil
            turtle.taskState = "idle"
            turtle.progress = nil
            turtle.currentPriority = 0
        end
    end

    if self.store then self.store:save() end
    return true
end

-- Update the arguments and put the task back into the queue. Any turtle
-- working on the old version of the task is freed; the scheduler reassigns
-- the task from scratch.
function TaskInstances:restart(instanceId, args)
    local instance = self:getById(instanceId)
    if not instance then return false, "Unknown task" end
    instance.args = args or instance.args
    instance.state = "queued"
    instance.statusText = "Awaiting worker assignment"
    instance.createdAt = Utils.now()

    for _, turtle in pairs(self.state.turtles or {}) do
        if turtle.taskId == instanceId then
            turtle.taskId = nil
            turtle.taskState = "idle"
            turtle.progress = nil
            turtle.currentPriority = 0
        end
    end

    if self.store then self.store:save() end
    return true
end

return TaskInstances
