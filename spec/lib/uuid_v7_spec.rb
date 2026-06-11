require 'spec_helper'
require_relative '../../lib/uuid_v7'

RSpec.describe UuidV7 do
  describe '.generate' do
    it 'returns a UUID v7 formatted string' do
      uuid = UuidV7.generate
      expect(uuid).to match(
        /\A[0-9a-f]{8}-[0-9a-f]{4}-7[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}\z/
      )
    end

    it 'embeds the current timestamp in the first 48 bits' do
      before_ms = (Time.now.to_f * 1000).to_i
      uuid      = UuidV7.generate
      after_ms  = (Time.now.to_f * 1000).to_i

      hex          = uuid.delete('-')
      timestamp_ms = hex[0..11].to_i(16)
      expect(timestamp_ms).to be_between(before_ms, after_ms)
    end

    it 'generates time-ordered values' do
      uuids = Array.new(20) { UuidV7.generate }
      expect(uuids).to eq(uuids.sort)
    end

    it 'generates unique values across 1000 calls' do
      uuids = Array.new(1000) { UuidV7.generate }
      expect(uuids.uniq.size).to eq(1000)
    end
  end
end
