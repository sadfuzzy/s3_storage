module StorageBackends
  class Base
    UUID_RE = /\A[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z/i

    def upload(id, binary_data)
      raise NotImplementedError, "#{self.class}#upload not implemented"
    end

    def download(id)
      raise NotImplementedError, "#{self.class}#download not implemented"
    end

    protected

    def validate_id!(id)
      raise ArgumentError, "invalid blob id: #{id.inspect}" unless id.is_a?(String) && id.match?(UUID_RE)
    end
  end
end
