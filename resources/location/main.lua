msix.commands.register("location", "location <session>", function(args, caller)
  if not caller or caller.console ~= true then return "Operator console required" end
  if not args[1] or args[1] == "" then return "Usage: location <session>" end
  local pose = msix.world.player_pose({session = args[1]})
  if not pose then return "No active position" end
  return string.format("%.2f %.2f %.2f", pose.x, pose.y, pose.z)
end)
