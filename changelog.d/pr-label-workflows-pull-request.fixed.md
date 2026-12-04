- The PR labeler and auto-merge label workflows run again: they now trigger on
  `pull_request`, since GitHub blocks `pull_request_target` on public
  repositories by default. Pull requests from forks are no longer labelled
  automatically.
