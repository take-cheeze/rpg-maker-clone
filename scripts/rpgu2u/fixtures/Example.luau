--[[:
@plugindesc U2U integration fixture: exercises the recovered annotation
  vocabulary (scalars, select, struct, array, command). Reconstructed from
  the demo's P2dPluginAnnotationParser literals; no sample ships with the
  demo, so this is the corpus scripts/rpgu2u/luau_check.rb guards.
@author knifefish

@param Enabled
@text Enabled
@type boolean
@default true

@param Amount
@text Amount
@type number
@min 0
@max 100
@default 5

@param Title
@text Title
@type string
@default Reward

@param Kind
@text Kind
@type select
@option Gold
@value gold
@option Item
@value item
@default gold

@param Drops
@text Drops
@type struct<Reward>[]

@command GiveReward
@text Give reward

@arg Amount
@type number
@default 1

@arg Kind
@type string
@default gold

@help
Gives the party a reward. Test-only: never executed in U2U here.
]]

--[[~struct~Reward:
@param Amount
@type number
@default 1

@param Kind
@type string
@default gold
]]

local updates = 0

on("game.update", function()
  updates = updates + 1
  if updates == 1 then
    print("Example: first game.update received")
  end
end)
