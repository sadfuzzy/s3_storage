module StorageBackends
  class Base
    def upload(id, binary_data)
      raise NotImplementedError, "#{self.class}#upload not implemented"
    end

    def download(id)
      raise NotImplementedError, "#{self.class}#download not implemented"
    end
  end
end
