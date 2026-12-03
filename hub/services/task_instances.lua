local Utils = dofile("/CC_RobotNet/hub/lib/utils.lua")

local TaskInstances = {}
TaskInstances.__index = TaskInstances

local function sortedArgumentNames(args)
    local names = {}
    for name in pairs(args or {}) do
        names[#names + 1] = name
    end
    table.sort(names)
    return names
end

local function readArgument(name, argumentType)
    while true do
        write(name .. " (" .. argumentType .. "): ")
        local raw = read()
        if raw == "q" or raw == "Q" then
            return nil, "cancelled"
        end

        if argumentType == "numeric" then
            local value = tonumber(raw)
            if Utils.isFiniteNumber(value) then
                return value
            end
            printError("Enter a valid number. Enter q to cancel.")
        elseif argumentType == "boolean" then
            local value = string.lower(tostring(raw or ""))
            if value == "true" or value == "yes" or value == "y" or value == "1" then
                return true
            elseif value == "false" or value == "no" or value == "n" or value == "0" then
                return false
            end
            printError("Enter true/false (yes/no). Enter q to cancel.")
        elseif argumentType == "string" then
            if raw ~= nil and raw ~= "" then
                return tostring(raw)
            end
            printError("Field is required. Enter a non-empty string or q to cancel.")
        else
            return nil, "Unsupported argument type: " .. tostring(argumentType)
        end
    end
end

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

function TaskInstances:createFromTerminal()
    local definitions = self.catalog:getTasks()
    if #definitions == 0 then
        term.clear()
        term.setCursorPos(1, 1)
        print("CC_RobotNet / CREATE TASK")
        print("---------------------------")
        printError("No task templates are available in GitHub tasks.json.")
        print("Press Enter to return to the monitor.")
        read()
        return false, "empty_catalog"
    end

    term.clear()
    term.setCursorPos(1, 1)
    print("CC_RobotNet / CREATE TASK")
    print("---------------------------")
    print("Choose a template from tasks.json:")

    for index, definition in ipairs(definitions) do
        print(string.format("%d. %s (id: %s)", index, definition.label, definition.id))
        if definition.description ~= "" then
            print("   " .. definition.description)
        end
    end
    print("")
    print("Enter the template number or q to cancel:")
    write("> ")
    local selected = read()
    if selected == "q" or selected == "Q" then
        return false, "cancelled"
    end

    local definitionIndex = tonumber(selected)
    local definition = definitionIndex and definitions[definitionIndex] or nil
    if not definition then
        printError("Invalid template number.")
        print("Press Enter to return to the monitor.")
        read()
        return false, "invalid_selection"
    end

    local args = {}
    local argumentNames = sortedArgumentNames(definition.args)

    print("")
    print("Task arguments: " .. definition.label)
    print("Enter q on any field to cancel.")

    for _, name in ipairs(argumentNames) do
        local value, err = readArgument(name, definition.args[name])
        if err then
            print("Task creation cancelled.")
            sleep(1)
            return false, err
        end
        args[name] = value
    end

    local sequence = self.state.nextTaskNumber
    self.state.nextTaskNumber = sequence + 1
    local instanceId = string.format("task-%06d", sequence)
    local now = Utils.now()

    local instance = {
        id = instanceId,
        definitionId = definition.id,
        label = definition.label,
        description = definition.description,
        args = args,
        createdAt = now,
        state = "queued",
        statusText = "Awaiting worker assignment"
    }

    self.state.taskInstances[#self.state.taskInstances + 1] = instance
    if self.store then
        local saved, saveError = self.store:save()
        if not saved then
            printError("Task created in memory but not saved: " .. tostring(saveError))
        end
    end

    print("")
    print("Task added: " .. instance.label)
    print("Task instance ID: " .. instance.id)
    sleep(1)
    return true, instance
end

return TaskInstances
