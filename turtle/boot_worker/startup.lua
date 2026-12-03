-- CC_RobotNet boot worker.
-- Connects to the hub and waits for a REFORMAT command, then reinstalls
-- itself as the requested role and reboots.

local protocol = "CC_RobotNet"
local OWNER = "andrei1112111"
local REPO = "CC_RobotNet"
local BRANCH = "main"

local function openModems()
    for _, side in ipairs(peripheral.getNames()) do
        if peripheral.getType(side) == "modem" then
            rednet.open(side)
        end
    end
end

openModems()
-- One host per turtle: the label when set, else the computer id.
pcall(rednet.host, protocol, "CC_RobotNet-boot-" .. tostring(os.getComputerLabel() or os.getComputerID()))

local serverId = nil
local lastHello = 0

local function now()
    return os.epoch and (os.epoch("utc") / 1000) or os.clock()
end

local function hello()
    rednet.broadcast({
        type = "HELLO",
        role = "boot",
        name = os.getComputerLabel() or nil
    }, protocol)
end

term.clear()
term.setCursorPos(1, 1)
print("CC_RobotNet boot worker")
print("Waiting for the hub...")

while true do
    if serverId == nil and now() - lastHello > 5 then
        lastHello = now()
        hello()
    end

    local sender, message = rednet.receive(protocol, 1)
    if sender and type(message) == "table" then
        if message.type == "WELCOME" then
            serverId = sender
            print("Connected to hub #" .. tostring(serverId))
        elseif message.type == "PING" then
            rednet.send(sender, { type = "PONG", nonce = message.nonce }, protocol)
        elseif message.type == "REFORMAT" and type(message.role) == "string" then
            print("Reformatting to " .. message.role)
            shell.run("wget run https://raw.githubusercontent.com/" .. OWNER .. "/" .. REPO .. "/" .. BRANCH .. "/turtle/install.lua " .. message.role)
            print("Installer finished without reboot; reconnecting.")
        end
    end
end
