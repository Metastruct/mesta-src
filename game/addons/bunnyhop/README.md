# bunnyhop

Bunny hopping as on Metastruct, and `autojump` to go with it.

- **Every jump off the ground makes you 1.5 times faster** (`sv_superjump`; 1 switches it off). On the ground friction
  slows you down again, so what adds up is jumping the moment you land. Up to `sv_maxvelocity`, 190 m/s; falls still
  end at 30 m/s.
- **Look down (60 degrees and more) while you jump**: speed turns into height, with sparks and a ping.
- **`bunny_hop_bounce_off_walls 1`**: such a jump also bounces you back from a wall ahead, 1.1 times as fast.
- **`autojump 1`**: hold the jump key and you jump again whenever you land. It waits on the ground while you are faster
  than `autojump_speed` (19 m/s, 4 times that while you run). In water, noclip, seats and vehicles the key works as ever.
- `bunny_hop_enabled 0`: jumps leave your speed alone.

For addons: `SV.setSuperJump(p, factor)` gives a player another factor until they die (1: none, nil: the server's), and
the client's hook `CanAutojump` returns false where the jump key means something else. Bots do not hop.

Both sides run the rule in the `Move` hook of `shared/pmove.lua`, so it is predicted.

Port of Metastruct's `fast_addons/bunnyhop.lua` (CapsAdmin, Python1320, SpiralP, Jule, Tenrys, Datamats and others) and
`fast_addons/client/autojump.lua` (Jule, Python1320, Ducky_Canard, notcake, PotcFdk and others). Metres instead of
Source's units (10000 u/s = 190 m/s, 1000 u/s = 19 m/s). The sounds are new (`tools/gen_bhop_sounds.py`, CC0).
License of the original: not defined.
