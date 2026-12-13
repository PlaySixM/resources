local command
msix = {
  commands = { register = function(name, _, callback)
    assert(name == "location")
    command = callback
  end },
  world = { player_pose = function(query)
    if query.session == "example" then return {x = 1, y = -2, z = 0.5} end
  end }
}
dofile("resources/location/main.lua")
local operator = {console = true}
assert(command({"example"}) == "Operator console required")
assert(command({"example"}, {console = false}) == "Operator console required")
assert(command({}, operator) == "Usage: location <session>")
assert(command({"unknown"}, operator) == "No active position")
assert(command({"example"}, operator) == "1.00 -2.00 0.50")
print("Location command passed five cases.")
