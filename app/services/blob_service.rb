class BlobService
  def initialize(
    backend:,
    backend_name: ENV.fetch('STORAGE_BACKEND', 'local'),
    resolver:     StorageBackends::Resolver
  )
    @backend      = backend
    @backend_name = backend_name
    @resolver     = resolver
  end

  def store(id:, binary_data:)
    ActiveRecord::Base.transaction do
      @backend.upload(id, binary_data)
      BlobMetadata.create!(
        id:              id,
        size:            binary_data.bytesize,
        storage_backend: @backend_name,
        created_at:      Time.current
      )
    end
  end

  def retrieve(id:)
    metadata    = BlobMetadata.find(id)
    backend     = @resolver.call(metadata.storage_backend)
    binary_data = backend.download(id)
    {
      data:       binary_data,
      size:       metadata.size,
      created_at: metadata.created_at,
    }
  end
end
