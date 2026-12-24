- **RPG Maker XP scripts can start threads.** `Thread.new`, `join`, `value`,
  `kill`, `Thread.pass` and a `sleep` that lets the others run work as Ruby
  1.8's did, with a turn for each thread at every `Graphics.update`.
