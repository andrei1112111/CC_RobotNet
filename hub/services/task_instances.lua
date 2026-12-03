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
            printError("Введите корректное число. Для отмены введите q.")
        elseif argumentType == "boolean" then
            local value = string.lower(tostring(raw or ""))
            if value == "true" or value == "yes" or value == "y" or value == "1" then
                return true
            elseif value == "false" or value == "no" or value == "n" or value == "0" then
                return false
            end
            printError("Введите true/false (yes/no). Для отмены введите q.")
        elseif argumentType == "string" then
            if raw ~= nil and raw ~= "" then
                return tostring(raw)
            end
            printError("Поле обязательно. Введите непустую строку или q для отмены.")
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
        print("CC_RobotNet / СОЗДАНИЕ ЗАДАЧИ")
        print("---------------------------")
        printError("В GitHub tasks.json нет доступных шаблонов задач.")
        print("Нажмите Enter для возврата к монитору.")
        read()
        return false, "empty_catalog"
    end

    term.clear()
    term.setCursorPos(1, 1)
    print("CC_RobotNet / СОЗДАНИЕ ЗАДАЧИ")
    print("---------------------------")
    print("Выберите шаблон из tasks.json:")

    for index, definition in ipairs(definitions) do
        print(string.format("%d. %s (id: %s)", index, definition.label, definition.id))
        if definition.description ~= "" then
            print("   " .. definition.description)
        end
    end
    print("")
    print("Введите номер шаблона или q для отмены:")
    write("> ")
    local selected = read()
    if selected == "q" or selected == "Q" then
        return false, "cancelled"
    end

    local definitionIndex = tonumber(selected)
    local definition = definitionIndex and definitions[definitionIndex] or nil
    if not definition then
        printError("Неверный номер шаблона.")
        print("Нажмите Enter для возврата к монитору.")
        read()
        return false, "invalid_selection"
    end

    local args = {}
    local argumentNames = sortedArgumentNames(definition.args)

    print("")
    print("Аргументы задачи: " .. definition.label)
    print("Для отмены на любом поле введите q.")

    for _, name in ipairs(argumentNames) do
        local value, err = readArgument(name, definition.args[name])
        if err then
            print("Создание задачи отменено.")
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
        statusText = "Ожидает назначения исполнителя"
    }

    self.state.taskInstances[#self.state.taskInstances + 1] = instance
    if self.store then
        local saved, saveError = self.store:save()
        if not saved then
            printError("Задача создана в памяти, но не сохранена: " .. tostring(saveError))
        end
    end

    print("")
    print("Задача добавлена: " .. instance.label)
    print("Task instance ID: " .. instance.id)
    sleep(1)
    return true, instance
end

return TaskInstances
