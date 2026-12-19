#!/usr/bin/env bash
# Exercise the Wio adapter through compiled Ruby with host descriptors.
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
nfcxx="${NFCXX_DIR:-$root/3rd/nfcxx}"
rt="$nfcxx/tests/mrbbc/runtime"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cd "$tmp"
cat > files.rb <<'RUBY'
path = "Save01.lsd"
raise if File.exist?(path)
File.open(path, "wb") { |f| f.write("abc\x00def") }
raise unless File.file?(path) && File.exist?(path) && File.size(path) == 7
File.open(path, "rb") do |f|
  raise unless f.read(3) == "abc" && f.read(4) == "\x00def"
end
File.open(path, File::RDONLY) do |f|
  raise unless f.read(3) == "abc" && f.read(4) == "\x00def"
end
payload = "a" * 511 + "\x00bc" + "d" * 513
File.write(path, payload)
raise unless File.read(path) == payload
File.open(path, File::RDONLY) do |f|
  raise unless f.read(514) == "a" * 511 + "\x00bc"
  raise unless f.read(1024) == "d" * 513 && f.read(1).nil?
end
File.write(path, "x")
raise unless File.read(path) == "x"
File.delete(path)
raise if File.file?(path)
begin
  File.open(path, "rb")
  raise
rescue Errno::ENOENT
  true
end
RUBY
"$nfcxx/bc2cpp/tools/mrbc_rb/bin/mrbc_rb" -o files.mrb files.rb
"${BC2CPP_MRBBC_LOWER:-$nfcxx/build/mrbbc/mrbbc_lower}" --value=8 --no-ic --sym-names files.mrb > files.ir
ruby "$nfcxx/scripts/pathb-c-emit.rb" files.ir > world.c
"${CC:-cc}" -std=gnu99 -Os -I"$rt" -DMRBBC_VALUE=8 -DMRBBC_HOST_IO=1 -DMRBBC_NO_REGEXP=1 -DMRBBC_CRMATH=0 \
  world.c "$rt/driver.c" "$rt/mrbrt.c" "$root/app/wio/mrbbc/files.c" "$rt/mrbrt_host_default.c" -lm -o files
./files | grep -x true
