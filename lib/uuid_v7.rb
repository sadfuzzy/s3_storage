require 'securerandom'

module UuidV7
  MUTEX = Mutex.new
  @last_ms = 0
  @seq = 0

  def self.generate
    MUTEX.synchronize do
      now_ms = (Time.now.to_f * 1000).to_i

      if now_ms > @last_ms
        @last_ms = now_ms
        @seq = SecureRandom.random_number(0x0FF)  # random start, leaves room to grow
      else
        now_ms = @last_ms
        @seq = (@seq + 1) & 0xFFF
      end

      rand_bytes = SecureRandom.bytes(8)

      bytes = [
        (now_ms >> 40) & 0xFF,
        (now_ms >> 32) & 0xFF,
        (now_ms >> 24) & 0xFF,
        (now_ms >> 16) & 0xFF,
        (now_ms >> 8)  & 0xFF,
         now_ms        & 0xFF,
        0x70 | ((@seq >> 8) & 0x0F),
        @seq & 0xFF,
        0x80 | (rand_bytes.getbyte(0) & 0x3F),
        *rand_bytes.bytes[1..7],
      ]

      hex = bytes.map { |b| format('%02x', b) }.join
      "#{hex[0..7]}-#{hex[8..11]}-#{hex[12..15]}-#{hex[16..19]}-#{hex[20..31]}"
    end
  end
end
