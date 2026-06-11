module StorageBackends
  class Database < Base
    def upload(id, binary_data)
      DatabaseStorageBlob.create!(blob_id: id, binary_data: binary_data)
    end

    def download(id)
      raw = DatabaseStorageBlob.where(blob_id: id).pick(:binary_data)
      raise ActiveRecord::RecordNotFound, "No blob with blob_id #{id}" if raw.nil?
      raw.b
    end
  end
end
