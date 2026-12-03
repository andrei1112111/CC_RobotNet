if fs.exists("/CC_RobotNet/hub/main.lua") then
    shell.run("/CC_RobotNet/hub/main")
else
    printError("CC_RobotNet Server is missing. Run the installer.")
end
