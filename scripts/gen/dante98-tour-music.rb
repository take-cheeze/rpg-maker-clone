# frozen_string_literal: true

# Songs and sound effects for dante98-tour.rb's games, in the text formats of
# 3rd/opendt/docs/cleanroom/spec/02. Between them they use every command.

LFO_WAVES = 4

# FM parts 1 to 3, the drum part D and the PSG parts 4 to 6.
def tour_song(wave)
  <<~MML.gsub("\n", "\r\n")
    ; tour song #{wave}
    SOUND:@1
    LFO: #{wave} 180 60 4 5
    OP1: 31 10 5 7 3 30 1 1 3 0
    OP2: 31 8 4 8 2 0 0 1 0 1
    OP3: 28 10 5 7 3 35 1 2 7 0
    OP4: 31 8 4 8 2 2 0 1 0 0
    SOUND:@2
    LFO: #{(wave + 1) % LFO_WAVES} 200 30 7 0
    OP1: 31 12 0 9 2 10 0 1 0 0
    OP2: 31 12 0 9 2 12 0 2 0 0
    OP3: 31 12 0 9 2 14 0 3 0 0
    OP4: 31 12 0 9 2 16 0 4 0 0
    SSGENV:@1 15 14 13 12 11 10
    -> 9 8 7 6 5 4
    STR:riff$ = c8 e8 g8 > c8 <
    1: T140 @1 V12 O4 L8 Q6 $riff$ $riff$ c4. d8 & d4 r4
    1: {2 c16 c+16 d#16 d-16 } W8 N5 c2 N-5 c2 N0 P20 c4 g4 P0 I4 2 8 c1 I0 0 0
    2: @2 V13 O3 L4 U4 2 8 c e g > c < U0 0 0 Q8 c2. r8 c32. d32 e16. f64
    3: @1 V11 O5 Y27 100 L16 {3 g a b a } P30 c2 > c2 < P0 {2 {2 c d } e } r1
    D: @2 V14 O2 L8 {8 c r c c }
    4: @1 V13 O4 L8 $riff$ N3 c4 N-3 e4 N0 {2 g16 a16 } U2 2 6 c1 U0 0 0
    5: V12 O3 L4 Q5 c e g c P10 c2 e2 P0 I2 2 6 c1 I0 0 0
    6: S10 M400 V16 O2 L4 c c & c r V9 c2
  MML
end

def tour_sounds
  parts = [
    ['TONE1: 400 -200 10 0', 'VOL1: 15 -12 10 0'],
    ['TONE1: 300 100 5 1', 'TONE2: 200 -50 5 2', 'VOL1: 14 0 5 0', 'VOL2: 12 -8 5 1'],
    ['NOISE: 3 10 15 10 1', 'VOL1: 15 -15 20 0', 'VOL2: 15 -15 20 2']
  ]
  # The game asks for numbers from 10 up; every third sound has a second part.
  text = (0..64).map do |n|
    lines = ["SOUND:@#{n} 20 2 2", *parts[n % 3]]
    lines += ['SOUND: 15 1 1', *parts[0]] if (n % 3).zero?
    lines
  end
  "; sounds\r\n#{text.join("\r\n")}\r\n"
end
