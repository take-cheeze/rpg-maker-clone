# Sourced by the tests of dynrpg-host and dynrpg-emu: the fixture plugin's battle, event command, variable, title,
# text and exit callbacks. Both hosts must answer as in hooks_answers.txt, which is
# Wine's; what differs between them is left out.
# check_hooks <folder with fixture.dll> <command that serves it there>...
check_hooks() {
  local folder=$1 here status=0
  shift
  here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
  mkdir -p "$folder/System"
  # Every 16x16 block of the System graphic is one color: 1 to 50.
  ruby -e '
    pixels = Array.new(80) { |y| Array.new(160) { |x| y / 16 * 10 + x / 16 + 1 }.pack("C*") }.reverse.join
    colors = Array.new(256) { |i| [i, 0, 0, 0].pack("C*") }.join
    start = 54 + colors.size
    print ["BM", start + pixels.size, 0, start, 40, 160, 80, 1, 8, 0, 0, 0, 0, 256, 0].pack("a2VVVVVVvvVVVVVV"), colors, pixels
  ' >"$folder/System/Skin.bmp"
  (cd "$folder" && "$@" <"$here/hooks_requests.txt") | tr -d '\r' |
    sed -n '/^fixture: title/,$p' | grep -v '^patch:' >"$folder/hooks.txt" || status=$?
  diff -u "$here/hooks_answers.txt" "$folder/hooks.txt" || { echo 'FAIL: the callbacks differ' >&2; exit 1; }
  [ "$status" = 0 ] || { echo "FAIL: exit status $status" >&2; exit 1; }
}
