# frozen_string_literal: true

# String#encode to and from UTF-16 and the Japanese code page, which the runtime leaves as they are, and
# Encoding::Converter. A String here cannot be marked as either, so the last ones made are remembered.
module RGSS
  module Transcoder
    KEPT = 16
    NAMES = {
      'UTF-16LE' => :utf16le, 'UTF-16BE' => :utf16be, 'SHIFT_JIS' => :cp932, 'SJIS' => :cp932, 'WINDOWS-31J' => :cp932,
      'CP932' => :cp932
    }.freeze
    @made = []

    class << self
      # One of NAMES' kinds; nil for those the runtime knows, and those nobody does.
      def kind(encoding) = encoding && NAMES[encoding.to_s.upcase]

      def convert(text, to, from, options)
        source = from ? kind(from) : made_as(text)
        target = kind(to)
        return RGSS.builtin_encode(text, to, from, options) unless source || target

        text = decode(text, source) if source
        target ? remember(encode(text, target), target) : finish(text, to, options)
      end

      # Marks a String as holding text of one of NAMES' kinds.
      def remember(text, kind)
        @made.shift if @made.size >= KEPT
        @made << [text, kind]
        text
      end

      private

      def finish(text, to, options)
        to.nil? || to.to_s.upcase == 'UTF-8' ? text : RGSS.builtin_encode(text, to, 'UTF-8', options)
      end

      def made_as(text)
        entry = @made.find { |made| made[0].equal?(text) }
        entry && entry[1]
      end

      def decode(bytes, kind)
        return Win32API::Windows.from_system(bytes.b) if kind == :cp932

        bytes = swap(bytes) if kind == :utf16be
        Win32API::Windows.units_to_utf8(bytes)
      end

      def encode(text, kind)
        return Win32API::Windows.to_system(text) if kind == :cp932

        # Invalid UTF-8 has no code points to convert.
        text = text.dup.force_encoding('UTF-8').scrub
        bytes = text.empty? ? ''.b : Win32API::Windows.to_utf16(text).b
        kind == :utf16be ? swap(bytes) : bytes
      end

      def swap(bytes) = bytes.unpack('v*').pack('n*')
    end
  end
end

class String
  def encode(to = nil, from = nil, **options)
    RGSS::Transcoder.convert(self, to, from, options)
  end

  def encode!(to = nil, from = nil, **options)
    kind = RGSS::Transcoder.kind(to)
    replace(encode(to, from, **options))
    RGSS::Transcoder.remember(self, kind) if kind
    self
  end
end

# Text converted piece by piece: each piece is taken for whole here.
class RGSS::Transcoder::Converter
  attr_reader :source_encoding, :destination_encoding

  def initialize(from, to, **options)
    @source_encoding = from
    @destination_encoding = to
    @options = options
  end

  def convert(text) = text.encode(@destination_encoding, @source_encoding, **@options)
  def finish = ''
end

# A `class Encoding` would make a new one, without the runtime's constants for encodings. Once Object has the constant,
# a script's `class Encoding` opens the runtime's.
Object.const_set(:Encoding, Encoding)
Encoding.const_set(:Converter, RGSS::Transcoder::Converter)
# The first ones, in Ruby 1.9's order, which scripts pick them by.
Encoding.define_singleton_method(:list) do
  [Encoding::BINARY, Encoding::UTF_8, Encoding::US_ASCII, Encoding::UTF_16BE, Encoding::UTF_16LE, Encoding::Shift_JIS,
   Encoding::Windows_31J]
end
