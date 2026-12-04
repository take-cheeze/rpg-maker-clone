- CI: the wio job refreshes the apt index before installing qemu-user-static, so a runner image whose index points
  at a replaced package no longer fails the job.
