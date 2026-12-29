# Bridge test slice 99_thruster_fluids.py
# A platform's thruster has fluid boxes: the pipes beside it are sent again as it comes and goes, and its fluids are read.

# (The fake game has no thruster prototype, and the registry keeps only the types there are: the list itself is read.)
th_src = open("mod/factorio-3d-bridge/scripts/registry.lua", encoding="utf-8").read()
th_list = th_src.split("local FLUID_TYPES = {", 1)[1].split("}", 1)[0]
check('"thruster"' in th_list, "a thruster holds fluids pipes connect to")
