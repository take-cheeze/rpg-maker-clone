- **Fixed the `mruby-test` failure in `Tyrano::AUDIO_BRIDGE_JS queues Howler ops
  for RGSS::Audio`.** The animationend test pumps `8_000_000.0` before the
  audio test, whose `1_000_000.0` pump rewound the host clock and stranded
  the Howl load timer scheduled against it, so the drain came back empty.
  The `tyrano_test.rb` pump values now run monotonically in file order.
