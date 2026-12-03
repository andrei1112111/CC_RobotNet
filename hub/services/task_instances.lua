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

return TaskInstances
