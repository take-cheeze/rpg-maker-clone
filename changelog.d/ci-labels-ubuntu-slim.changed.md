- CI's label-management jobs (`auto-merge-label.yml`'s `label` and
  `labels.yml`'s `sync`) run on the `ubuntu-slim` runner instead of
  `ubuntu-24.04`. Neither needs build tooling, so the small image (1 CPU,
  5 GB RAM, 15-minute cap) covers them at a lower rate, the same reasoning as
  `preview-gate` in `build.yml`. The image only preinstalls `gh` and `jq`, not
  a Ruby interpreter, so `sync` installs one with `ruby/setup-ruby` first.
