# frozen_string_literal: true

# Bounds framework-maixduino's I2C wait loops with a real timeout. TwoWire::writeTransmission/readTransmission
# (Wire.cpp) spin on the K210's I2C status/FIFO registers with only a tx_abrt_source check, and an address that
# cannot cleanly NACK wedges a real Amigo there for good (a CPU reset does not clear it). Both loops now give up
# after kI2cTimeoutMs, reset the peripheral (disable/re-enable, as TwoWire::begin/setClock do) and return 5, apart
# from the abort path's 4, so a caller can tell "wedged" from "NACKed".
#
# It patches the installed package in place: a PlatformIO framework package cannot be forked one file at a time.
# Idempotent (it checks for its own marker), so every build, CI's included, can run it.
# Run by patch_wire_i2c_timeout.py (the PlatformIO pre-script) with framework-maixduino's dir.
#
#   ruby app/maix/patch_wire_i2c_timeout.rb FRAMEWORK_DIR

MARKER = '__i2c_patch_deadline'

WRITE_OLD = <<~CPP.chomp
      while ( (i2c_adapter->status & I2C_STATUS_ACTIVITY) ||
              !(i2c_adapter->status & I2C_STATUS_TFE) )
      {
          if (i2c_adapter->tx_abrt_source != 0)
          {
              i2c_adapter->clr_tx_abrt;
              usleep(10);
              return 4;
          }
      }

      return 0;
  }

  int
  TwoWire::readTransmission
CPP

WRITE_NEW = <<~CPP.chomp
      {
          uint32_t __i2c_patch_deadline = millis() + kI2cTimeoutMs;
          while ( (i2c_adapter->status & I2C_STATUS_ACTIVITY) ||
                  !(i2c_adapter->status & I2C_STATUS_TFE) )
          {
              if (i2c_adapter->tx_abrt_source != 0)
              {
                  i2c_adapter->clr_tx_abrt;
                  usleep(10);
                  return 4;
              }
              if (millis() > __i2c_patch_deadline)
              {
                  i2c_adapter->enable = 0;
                  i2c_adapter->enable = I2C_ENABLE_ENABLE;
                  return 5;
              }
          }
      }

      return 0;
  }

  int
  TwoWire::readTransmission
CPP

# Verbatim: a squiggly heredoc would strip the loop's own 4-space indent.
READ_OLD = <<-CPP.chomp
    while (receive_buf_len || rx_len)
    {
        fifo_len = i2c_adapter->rxflr;
CPP

READ_NEW = <<-CPP.chomp
    uint32_t __i2c_patch_deadline = millis() + kI2cTimeoutMs;
    while (receive_buf_len || rx_len)
    {
        if (millis() > __i2c_patch_deadline)
        {
            i2c_adapter->enable = 0;
            i2c_adapter->enable = I2C_ENABLE_ENABLE;
            return 5;
        }
        fifo_len = i2c_adapter->rxflr;
CPP

HEADER_OLD = '#include "Wire.h"'
# Names the .py hook so a patched Wire.cpp stays byte-identical to what that hook always wrote.
HEADER_NEW = <<~CPP.chomp
  #include "Wire.h"

  // See app/maix/patch_wire_i2c_timeout.py.
  static constexpr uint32_t kI2cTimeoutMs = 50;
  // __i2c_patch_deadline
CPP

wire_cpp = File.join(ARGV.fetch(0), 'libraries', 'Wire', 'src', 'Wire.cpp')
exit unless File.file?(wire_cpp)

# The package ships CRLF files; compare and write LF, as the old Python hook (text mode) did.
content = File.binread(wire_cpp).gsub("\r\n", "\n")
exit if content.include?(MARKER) # already patched

{ HEADER_OLD => 'header include', WRITE_OLD => 'writeTransmission wait loop',
  READ_OLD => 'readTransmission wait loop' }.each do |old, what|
  abort "Wire.cpp #{what} not found -- framework version changed?" unless content.include?(old)
end

content = content.sub(HEADER_OLD) { HEADER_NEW }.sub(WRITE_OLD) { WRITE_NEW }.sub(READ_OLD) { READ_NEW }
File.binwrite(wire_cpp, content)
