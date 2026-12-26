- `app/wio/mrbbc/build.sh` trims the runtime to the builtins the program
  reaches (nfcxx's `scripts/mrbbc-used-builtins.rb`). With the newer nfcxx
  pin the whole runtime no longer fits the Wio's 512 KiB flash with 8-byte
  values, which failed the `wio-arduino` tests.
