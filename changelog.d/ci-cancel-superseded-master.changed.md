- **CI cancels a superseded master run.** A push to master cancels the CI run
  still going for the previous master commit, as a pull request push already
  does for its PR, so a burst of merges no longer queues one full device run
  per merge ahead of the pull requests.
