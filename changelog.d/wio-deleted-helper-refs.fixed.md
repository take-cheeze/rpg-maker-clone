- **Wio build**: loading a save and using an item in battle no longer raise
  `NoMethodError` on the Wio. They called helpers the Wio-only rewrite deletes;
  the build and `scripts/wio/strip_scripts_check.rb` now fail on any reference
  left to a deleted helper.
