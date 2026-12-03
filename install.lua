print("Welcome to CC_RobotNet installer!")

local BRANCH = "main"
local OWNER = "andrei1112111"
local REPO = "CC_RobotNet"
local ROOT = "/CC_RobotNet"

print("Now we are going to install andrei1112111/CC_RobotNet")
print("Meke sure there is a primery computer. NOT A TURTLE")
write("Press enter to continue: ")
read()

local base = "https://raw.githubusercontent.com/" .. OWNER .. "/" .. REPO .. "/" .. BRANCH .. "/"
local function getText(url)
    local response, err = http.get({ url = url, headers = { ["User-Agent"] = "CC-Tweaked-Fleet" }, timeout = 20 })
    if not response then return nil, err or "HTTP request failed" end
    local code = response.getResponseCode and response.getResponseCode() or 200
    local body = response.readAll()
    response.close()
    if code < 200 or code >= 300 then return nil, "HTTP status " .. tostring(code) end
    return body
end
local function ensureParent(path)
    local parent = fs.getDir(path)
    if parent ~= "" then fs.makeDir(parent) end
end

term.clear()
term.setCursorPos(1, 1)

local manifestText, err = getText(base .. "manifest.json")
if not manifestText then
    printError("Cannot download manifest: " .. tostring(err))
    return
end

local ok, manifest = pcall(textutils.unserializeJSON, manifestText)
if not ok or type(manifest) ~= "table" or type(manifest.files) ~= "table" then
    printError("Invalid manifest.json")
    return
end

fs.makeDir(ROOT)
local total = #manifest.files
for index, relative in ipairs(manifest.files) do
    if type(relative) ~= "string" or relative:find("..", 1, true) or relative:sub(1, 1) == "/" then
        printError("Unsafe path in manifest: " .. tostring(relative))
        return
    end

    write(("[%d/%d] %s ... "):format(index, total, relative))
    local body, downloadErr = getText(base .. relative)
    if not body then
        print("FAILED")
        printError(tostring(downloadErr))
        return
    end

    local destination = ROOT .. "/" .. relative
    ensureParent(destination)
    local handle = fs.open(destination .. ".tmp", "w")
    if not handle then
        print("FAILED")
        printError("Cannot write " .. destination)
        return
    end
    handle.write(body)
    handle.close()
    if fs.exists(destination) then fs.delete(destination) end
    fs.move(destination .. ".tmp", destination)
    print("OK")
end

local startup = fs.open("/startup.lua", "w")
startup.writeLine('-- Launch CC_RobotNet')
startup.writeLine('shell.run("/CC_RobotNet/hub/startup.lua")')
startup.close()

print("")
print("Installed CC_RobotNet " .. tostring(manifest.version or "unknown"))
print("A startup.lua was set up at the computer root.")

write("Press enter to launch CC_RobotNet: ")
read()

shell.run("/CC_RobotNet/hub/startup.lua")
