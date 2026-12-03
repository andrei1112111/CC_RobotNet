local Utils = {}

function Utils.now()
    if os.epoch then
        return os.epoch("utc") / 1000
    end
    return os.clock()
end

function Utils.isFiniteNumber(value)
    return type(value) == "number"
        and value == value
        and value ~= math.huge
        and value ~= -math.huge
end

function Utils.clamp(value, minValue, maxValue)
    if value < minValue then return minValue end
    if value > maxValue then return maxValue end
    return value
end

function Utils.safeString(value, fallback)
    if type(value) == "string" and value ~= "" then return value end
    return fallback or ""
end

function Utils.utf8Length(value)
    local text = tostring(value or "")
    local count = 0
    local index = 1

    while index <= #text do
        local byte = text:byte(index)
        local step = 1
        if byte >= 240 then
            step = 4
        elseif byte >= 224 then
            step = 3
        elseif byte >= 192 then
            step = 2
        end
        index = index + step
        count = count + 1
    end

    return count
end

function Utils.utf8Sub(value, maxChars)
    local text = tostring(value or "")
    if maxChars <= 0 then return "" end

    local index = 1
    local count = 0
    local last = 0

    while index <= #text and count < maxChars do
        local byte = text:byte(index)
        local step = 1
        if byte >= 240 then
            step = 4
        elseif byte >= 224 then
            step = 3
        elseif byte >= 192 then
            step = 2
        end
        last = math.min(#text, index + step - 1)
        index = index + step
        count = count + 1
    end

    return text:sub(1, last)
end

function Utils.fit(value, width)
    if width <= 0 then return "" end
    local text = tostring(value or "")
    local clipped = Utils.utf8Sub(text, width)
    local length = Utils.utf8Length(clipped)
    if length < width then
        return clipped .. string.rep(" ", width - length)
    end
    return clipped
end

function Utils.formatAge(seconds)
    if not Utils.isFiniteNumber(seconds) or seconds < 0 then
        seconds = 0
    end

    if seconds < 60 then
        return string.format("%ds", math.floor(seconds))
    elseif seconds < 3600 then
        return string.format("%dm", math.floor(seconds / 60))
    end

    return string.format("%dh %02dm", math.floor(seconds / 3600), math.floor((seconds % 3600) / 60))
end

function Utils.safeJson(value)
    local ok, result = pcall(textutils.serializeJSON, value or {})
    if ok and type(result) == "string" then return result end
    return "{}"
end

function Utils.sortedValues(map, comparator)
    local values = {}
    for _, value in pairs(map or {}) do
        values[#values + 1] = value
    end
    table.sort(values, comparator)
    return values
end

return Utils
