- The Wio keeps every function the traced map, battle, menu and title frames run in internal flash, and the lookup
  tables those frames read most (`data` lines in `app/wio/qspi_xip_placement.txt`): none of the traced scenes
  fetches an instruction from the QSPI flash any more, at about 35 KB more internal flash.
